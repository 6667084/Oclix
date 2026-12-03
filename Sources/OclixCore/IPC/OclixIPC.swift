import Darwin
import Foundation
import Security

@_silgen_name("csops")
private func oclix_csops(
    _ pid: pid_t,
    _ ops: UInt32,
    _ useraddr: UnsafeMutableRawPointer?,
    _ usersize: Int
) -> Int32

@_silgen_name("csops_audittoken")
private func oclix_csops_audittoken(
    _ pid: pid_t,
    _ ops: UInt32,
    _ useraddr: UnsafeMutableRawPointer?,
    _ usersize: Int,
    _ token: UnsafeMutablePointer<audit_token_t>
) -> Int32

private enum KernelCSOps {
    static let status: UInt32 = 0              // CS_OPS_STATUS
    static let cdhash: UInt32 = 5              // CS_OPS_CDHASH
    static let identity: UInt32 = 11           // CS_OPS_IDENTITY
    static let teamID: UInt32 = 14             // CS_OPS_TEAMID
    static let validationCategory: UInt32 = 17 // CS_OPS_VALIDATION_CATEGORY

    static let flagValid: UInt32 = 0x0000_0001          // CS_VALID
    static let flagAdHoc: UInt32 = 0x0000_0002          // CS_ADHOC
    static let flagPlatformBinary: UInt32 = 0x0400_0000 // CS_PLATFORM_BINARY
    static let validationCategoryLocalSigning: UInt32 = 7
    static let validationCategoryNone: UInt32 = 10
}

public enum OclixIPC {
    public static let hostBundleIdentifier = "io.github.6667084.oclix"
    public static let finderExtensionBundleIdentifier = "io.github.6667084.oclix.FinderSync"

    /// Payload-less distributed notification posted ONLY by the host app to tell FinderSync
    /// to re-fetch its minimal menu snapshot over the mutually authenticated Unix socket.
    public static let snapshotChangedPingNotification = Notification.Name("io.github.6667084.oclix.snapshotPing.v2")

    /// Maximum request age accepted by the IPC server for replay protection.
    public static let maxRequestSkewSeconds: TimeInterval = 30.0

    /// Maximum UTF-8 byte length permitted inside Darwin `sockaddr_un.sun_path` (104 bytes minus NUL terminator).
    public static let maxUnixSocketPathBytes = 103

    /// Shortest sandbox-accessible Unix domain socket path inside FinderSync's own container (`Data/s`).
    /// Suffix length is 61 bytes; supports home directories up to 42 bytes (usernames up to ~35 chars).
    public static func defaultSocketPath() -> String {
        let realHome = realUserHomeDirectory()
        return "\(realHome)/Library/Containers/\(finderExtensionBundleIdentifier)/Data/s"
    }

    public static func validateSocketPathLength(_ path: String) -> (valid: Bool, byteCount: Int) {
        let len = path.utf8.count
        return (len <= maxUnixSocketPathBytes, len)
    }

    /// Resolves the actual user home directory even when invoked inside an App Sandbox container.
    public static func realUserHomeDirectory() -> String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir {
            return String(cString: dir)
        }
        return NSHomeDirectory()
    }
}

public enum IPCServerStartResult: Equatable, Sendable {
    case started
    case socketPathTooLong(path: String, byteCount: Int, maxBytes: Int)
    case bindFailed(String)

    public var isStarted: Bool {
        if case .started = self { return true }
        return false
    }
}

/// Atomic cross-process single-instance file lock (`O_EXLOCK | O_NONBLOCK`) so overlapping launches
/// never steal or unlink each other's live IPC socket.
public final class OclixInstanceLock: @unchecked Sendable {
    private let lockPath: String
    private var fd: Int32 = -1
    private let guardLock = NSLock()

    public init(lockPath: String? = nil) {
        if let custom = lockPath {
            self.lockPath = custom
        } else {
            let store = SharedConfigStore()
            self.lockPath = store.baseDirectory.appendingPathComponent(".instance.lock").path
        }
    }

    deinit {
        release()
    }

    /// Attempts to acquire an exclusive non-blocking BSD open lock (`O_EXLOCK | O_NONBLOCK`) atomically.
    public func tryAcquire() -> Bool {
        guardLock.lock()
        defer { guardLock.unlock() }
        if fd >= 0 { return true }

        let parent = URL(fileURLWithPath: lockPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)

        let opened = Darwin.open(lockPath, O_CREAT | O_RDWR | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard opened >= 0 else { return false }

        _ = Darwin.ftruncate(opened, 0)
        let pidStr = "\(ProcessInfo.processInfo.processIdentifier)\n"
        _ = pidStr.withCString { Darwin.write(opened, $0, strlen($0)) }
        self.fd = opened
        return true
    }

    public func release() {
        guardLock.lock()
        let current = fd
        fd = -1
        guardLock.unlock()
        if current >= 0 {
            Darwin.close(current)
        }
    }
}

public enum FinderActionCommand: String, Codable, Sendable {
    case openWithApp
    case createNewFile
    case copyPath
    case copyFileName
    case directDelete
    case toggleHidden
    case openQuickFolder
    case airDrop
    case runCustomShell
    case ocrFiles
    case translateFiles
    case openSettings
}

/// Action request sent from `OclixFinderSync.appex` to `Oclix.app` over the mutually authenticated IPC socket.
/// Intentionally has NO `skipConfirmation` field: destructive confirmation is always enforced by the host.
public struct FinderActionRequest: Codable, Sendable, Equatable {
    public var requestID: UUID
    public var command: FinderActionCommand
    public var targetPaths: [String]
    public var directoryPath: String?
    public var itemId: String?
    public var isFromItemSelection: Bool
    public var timestamp: Date

    public init(
        requestID: UUID = UUID(),
        command: FinderActionCommand,
        targetPaths: [String],
        directoryPath: String? = nil,
        itemId: String? = nil,
        isFromItemSelection: Bool = false,
        timestamp: Date = Date()
    ) {
        self.requestID = requestID
        self.command = command
        self.targetPaths = targetPaths
        self.directoryPath = directoryPath
        self.itemId = itemId
        self.isFromItemSelection = isFromItemSelection
        self.timestamp = timestamp
    }
}

public enum OclixIPCEnvelopeRequest: Codable, Sendable {
    case fetchSnapshot
    case executeAction(FinderActionRequest)
    case handoffURLs(requestID: UUID, urls: [String])
    case activateDashboard
}

public enum OclixIPCEnvelopeResponse: Codable, Sendable {
    case snapshot(FinderMenuSnapshot)
    case ack(accepted: Bool, reason: String?)
    case unauthorized
}

public struct IPCPeerIdentity: Sendable, Equatable {
    public let pid: pid_t
    public let executablePath: String
    public let bundleIdentifier: String?
    public let teamIdentifier: String?
    public let cdHash: Data?
    public let isAdHocSigned: Bool
    public let isCodeSignatureValid: Bool

    public init(
        pid: pid_t,
        executablePath: String,
        bundleIdentifier: String?,
        teamIdentifier: String?,
        cdHash: Data?,
        isAdHocSigned: Bool = false,
        isCodeSignatureValid: Bool
    ) {
        self.pid = pid
        self.executablePath = executablePath
        self.bundleIdentifier = bundleIdentifier
        self.teamIdentifier = teamIdentifier
        self.cdHash = cdHash
        self.isAdHocSigned = isAdHocSigned
        self.isCodeSignatureValid = isCodeSignatureValid
    }
}

public enum IPCPeerAuthenticator {
    public struct SigningMetadata: Sendable, Equatable {
        public let bundleID: String?
        public let teamID: String?
        public let cdHash: Data?
        public let isAdHocSigned: Bool
    }

    /// Startup-pinned peer trust anchor captured once from the verified on-disk bundle across all Mach-O slices
    /// (supporting Universal arm64 + x86_64 builds including Rosetta pairs) so live runtime connections
    /// do not blindly re-trust later on-disk mutations.
    public struct PinnedBundleTrustAnchor: Sendable {
        public let expectedBundleID: String
        public let expectedCanonicalExecPath: String
        public let trustedCDHashes: Set<Data>
        public let requiredTeamID: String?
        public let selfIsAdHoc: Bool

        public func matches(_ peer: IPCPeerIdentity) -> Bool {
            guard peer.isCodeSignatureValid,
                  peer.bundleIdentifier == expectedBundleID,
                  !peer.executablePath.isEmpty,
                  !trustedCDHashes.isEmpty else {
                return false
            }
            let actualExec = URL(fileURLWithPath: peer.executablePath).resolvingSymlinksInPath().path
            guard actualExec == expectedCanonicalExecPath else { return false }
            guard let peerHash = peer.cdHash, trustedCDHashes.contains(peerHash) else { return false }

            // Explicit ad-hoc vs Developer ID Team ID discipline (fail-closed on anomalous missing Team ID)
            if let reqTeam = requiredTeamID {
                guard peer.teamIdentifier == reqTeam else { return false }
            } else {
                // Only permit nil Team ID when BOTH self and peer are legitimately ad-hoc signed
                guard selfIsAdHoc && peer.isAdHocSigned else { return false }
            }
            return true
        }
    }

    public static func inspectPeer(socketFD: Int32) -> IPCPeerIdentity? {
        let localPeerTokenOpt: Int32 = 0x006 // LOCAL_PEERTOKEN
        var token = audit_token_t()
        var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socketFD, SOL_LOCAL, localPeerTokenOpt, &token, &tokenLen) == 0,
              Int(tokenLen) == MemoryLayout<audit_token_t>.size else {
            return nil
        }

        let pid = pid_t(bitPattern: token.val.5)
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        let execPath: String
        if pathLen > 0 {
            let bytes = pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }
            execPath = String(decoding: bytes, as: UTF8.self)
        } else {
            execPath = ""
        }

        let tokenData = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
        var guestCode: SecCode?
        let attrs = [kSecGuestAttributeAudit as String: tokenData] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &guestCode) == errSecSuccess,
              let code = guestCode else {
            return nil
        }

        guard SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }

        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sc = staticCode else {
            return nil
        }
        guard let info = readSigningInfo(staticCode: sc) else {
            return nil
        }

        return IPCPeerIdentity(
            pid: pid,
            executablePath: execPath,
            bundleIdentifier: info.bundleID,
            teamIdentifier: info.teamID,
            cdHash: info.cdHash,
            isAdHocSigned: info.isAdHocSigned,
            isCodeSignatureValid: true
        )
    }

    private static func resolveKernelAdHoc(
        csFlags: UInt32,
        teamID: String?,
        validationCategory: UInt32?
    ) -> Bool {
        if (csFlags & KernelCSOps.flagAdHoc) != 0 {
            return true
        }
        // On macOS 15+ Apple Silicon, XNU clears CS_ADHOC (0x2) from p_csflags returned by CS_OPS_STATUS,
        // while reporting CS_VALIDATION_CATEGORY_NONE (10) or LOCAL_SIGNING (7), no Team ID, and no platform bit.
        guard teamID == nil, (csFlags & KernelCSOps.flagPlatformBinary) == 0 else {
            return false
        }
        if let vc = validationCategory {
            return vc == KernelCSOps.validationCategoryNone || vc == KernelCSOps.validationCategoryLocalSigning
        }
        return false
    }

    /// Zero-disk-read kernel peer inspection via `LOCAL_PEERCRED` + `LOCAL_PEERTOKEN` + `csops_audittoken`.
    /// Safe inside macOS App Sandbox (never reads parent `.app` files on disk, avoiding `-67014 / -67028` denials)
    /// and 50-100x faster than `SecCodeCheckValidity`.
    public static func inspectPeerViaKernel(socketFD: Int32) -> IPCPeerIdentity? {
        // 1. Verify peer belongs to the exact same UID
        var cred = xucred()
        var credLen = socklen_t(MemoryLayout<xucred>.size)
        guard getsockopt(socketFD, SOL_LOCAL, LOCAL_PEERCRED, &cred, &credLen) == 0,
              cred.cr_uid == getuid() else {
            return nil
        }

        // 2. Fetch kernel-bound audit token (prevents PID reuse races)
        let localPeerTokenOpt: Int32 = 0x006 // LOCAL_PEERTOKEN
        var token = audit_token_t()
        var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socketFD, SOL_LOCAL, localPeerTokenOpt, &token, &tokenLen) == 0,
              Int(tokenLen) == MemoryLayout<audit_token_t>.size else {
            return nil
        }

        let pid = pid_t(bitPattern: token.val.5)
        guard pid > 0 else { return nil }

        // 3. Query kernel-verified code signing status, CDHash, identity, Team ID & validation category (zero file I/O)
        var csFlags: UInt32 = 0
        guard oclix_csops_audittoken(pid, KernelCSOps.status, &csFlags, MemoryLayout<UInt32>.size, &token) == 0 else {
            return nil
        }
        let isValid = (csFlags & KernelCSOps.flagValid) != 0
        guard isValid else { return nil }

        var cdHashBuf = [UInt8](repeating: 0, count: 20)
        guard oclix_csops_audittoken(pid, KernelCSOps.cdhash, &cdHashBuf, cdHashBuf.count, &token) == 0 else {
            return nil
        }
        let cdHash = Data(cdHashBuf)

        var idBuf = [UInt8](repeating: 0, count: 512)
        guard oclix_csops_audittoken(pid, KernelCSOps.identity, &idBuf, idBuf.count, &token) == 0 else {
            return nil
        }
        let idBytes = idBuf.dropFirst(8).prefix(while: { $0 != 0 })
        let bundleID = String(decoding: idBytes, as: UTF8.self)
        guard !bundleID.isEmpty else { return nil }

        var teamID: String? = nil
        var teamBuf = [UInt8](repeating: 0, count: 512)
        if oclix_csops_audittoken(pid, KernelCSOps.teamID, &teamBuf, teamBuf.count, &token) == 0 {
            let tBytes = teamBuf.dropFirst(8).prefix(while: { $0 != 0 })
            let parsedTeam = String(decoding: tBytes, as: UTF8.self)
            if !parsedTeam.isEmpty {
                teamID = parsedTeam
            }
        }

        var valCatRaw: UInt32 = 0
        let valCat: UInt32? = (oclix_csops_audittoken(
            pid,
            KernelCSOps.validationCategory,
            &valCatRaw,
            MemoryLayout<UInt32>.size,
            &token
        ) == 0) ? valCatRaw : nil

        let isAdHoc = resolveKernelAdHoc(csFlags: csFlags, teamID: teamID, validationCategory: valCat)

        var execPath = ""
        var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
        if pathLen > 0 {
            let bytes = pathBuf.prefix(Int(pathLen)).map { UInt8(bitPattern: $0) }
            execPath = String(decoding: bytes, as: UTF8.self)
        }

        return IPCPeerIdentity(
            pid: pid,
            executablePath: execPath,
            bundleIdentifier: bundleID,
            teamIdentifier: teamID,
            cdHash: cdHash,
            isAdHocSigned: isAdHoc,
            isCodeSignatureValid: true
        )
    }

    /// Reads the current process's kernel-verified code-signing identity with zero disk reads (App Sandbox safe).
    public static func currentProcessKernelSigningMetadata() -> SigningMetadata? {
        let pid = getpid()
        var csFlags: UInt32 = 0
        guard oclix_csops(pid, KernelCSOps.status, &csFlags, MemoryLayout<UInt32>.size) == 0,
              (csFlags & KernelCSOps.flagValid) != 0 else {
            return nil
        }

        var cdHashBuf = [UInt8](repeating: 0, count: 20)
        let cdHash: Data? = (oclix_csops(pid, KernelCSOps.cdhash, &cdHashBuf, cdHashBuf.count) == 0)
            ? Data(cdHashBuf)
            : nil

        var idBuf = [UInt8](repeating: 0, count: 512)
        var bundleID: String? = nil
        if oclix_csops(pid, KernelCSOps.identity, &idBuf, idBuf.count) == 0 {
            let s = String(decoding: idBuf.dropFirst(8).prefix(while: { $0 != 0 }), as: UTF8.self)
            if !s.isEmpty { bundleID = s }
        }

        var teamID: String? = nil
        var teamBuf = [UInt8](repeating: 0, count: 512)
        if oclix_csops(pid, KernelCSOps.teamID, &teamBuf, teamBuf.count) == 0 {
            let s = String(decoding: teamBuf.dropFirst(8).prefix(while: { $0 != 0 }), as: UTF8.self)
            if !s.isEmpty { teamID = s }
        }

        var valCatRaw: UInt32 = 0
        let valCat: UInt32? = (oclix_csops(
            pid,
            KernelCSOps.validationCategory,
            &valCatRaw,
            MemoryLayout<UInt32>.size
        ) == 0) ? valCatRaw : nil

        var isAdHoc = resolveKernelAdHoc(csFlags: csFlags, teamID: teamID, validationCategory: valCat)
        if !isAdHoc && teamID == nil && (csFlags & KernelCSOps.flagPlatformBinary) == 0 {
            isAdHoc = currentProcessSigningMetadata()?.isAdHocSigned ?? false
        }

        return SigningMetadata(bundleID: bundleID, teamID: teamID, cdHash: cdHash, isAdHocSigned: isAdHoc)
    }

    /// Sandbox-safe server verifier for `OclixFinderSync.appex`: authenticates the host `Oclix.app` purely via
    /// kernel code-signing attributes without ever attempting forbidden `file-read-data` against parent bundle files.
    public static func makeSandboxSafeHostVerifier(
        extensionBundleURL: URL = Bundle.main.bundleURL
    ) -> @Sendable (IPCPeerIdentity) -> Bool {
        let selfMeta = currentProcessKernelSigningMetadata() ?? currentProcessSigningMetadata()
        let expectedHostExec = extensionBundleURL
            .deletingLastPathComponent() // PlugIns
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // Oclix.app
            .appendingPathComponent("Contents/MacOS/Oclix")
            .resolvingSymlinksInPath()
            .path

        return { serverPeer in
            guard let selfMeta,
                  serverPeer.isCodeSignatureValid,
                  serverPeer.bundleIdentifier == OclixIPC.hostBundleIdentifier,
                  serverPeer.cdHash != nil else {
                return false
            }

            if let reqTeam = selfMeta.teamID {
                guard serverPeer.teamIdentifier == reqTeam else { return false }
            } else {
                guard selfMeta.isAdHocSigned && serverPeer.isAdHocSigned else { return false }
            }

            // Fail-closed: always require readable canonical executable path matching exact parent Oclix.app
            guard !serverPeer.executablePath.isEmpty else { return false }
            let actualExec = URL(fileURLWithPath: serverPeer.executablePath).resolvingSymlinksInPath().path
            guard actualExec == expectedHostExec else { return false }
            return true
        }
    }

    public static func readSigningInfo(at bundleOrBinaryURL: URL) -> SigningMetadata? {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleOrBinaryURL as CFURL, [], &staticCode) == errSecSuccess,
              let sc = staticCode else {
            return nil
        }
        guard SecStaticCodeCheckValidity(sc, [], nil) == errSecSuccess else {
            return nil
        }
        return readSigningInfo(staticCode: sc)
    }

    /// Reads verified CDHashes across all Mach-O architecture slices (`arm64`, `x86_64`, plus default slice)
    /// so Universal bundles authenticate both native and Rosetta peers accurately.
    public static func readAllSliceCDHashes(at bundleOrBinaryURL: URL) -> Set<Data> {
        var hashes = Set<Data>()
        if let def = readSigningInfo(at: bundleOrBinaryURL), let h = def.cdHash {
            hashes.insert(h)
        }
        for arch in ["arm64", "x86_64"] {
            var staticCode: SecStaticCode?
            let attrs = [kSecCodeAttributeArchitecture as String: arch] as CFDictionary
            if SecStaticCodeCreateWithPathAndAttributes(bundleOrBinaryURL as CFURL, [], attrs, &staticCode) == errSecSuccess,
               let sc = staticCode,
               SecStaticCodeCheckValidity(sc, [], nil) == errSecSuccess,
               let info = readSigningInfo(staticCode: sc),
               let h = info.cdHash {
                hashes.insert(h)
            }
        }
        return hashes
    }

    public static func currentProcessSigningMetadata() -> SigningMetadata? {
        var selfCode: SecCode?
        guard SecCodeCopySelf([], &selfCode) == errSecSuccess, let code = selfCode else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let sc = staticCode else { return nil }
        return readSigningInfo(staticCode: sc)
    }

    public static func currentProcessTeamIdentifier() -> String? {
        currentProcessSigningMetadata()?.teamID
    }

    private static func readSigningInfo(staticCode: SecStaticCode) -> SigningMetadata? {
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any] else {
            return nil
        }
        let bid = dict[kSecCodeInfoIdentifier as String] as? String
        let rawTeam = dict[kSecCodeInfoTeamIdentifier as String] as? String
        let team = (rawTeam?.isEmpty == false) ? rawTeam : nil
        let cdHash = dict[kSecCodeInfoUnique as String] as? Data
        let codeFlags = (dict[kSecCodeInfoFlags as String] as? UInt32) ?? 0
        let adHocBit: UInt32 = 0x0002 // kSecCodeSignatureAdhoc
        let isAdHoc = (codeFlags & adHocBit) != 0
        // Fail-closed if Team ID is missing on a non-ad-hoc signed binary
        if team == nil && !isAdHoc {
            return nil
        }
        return SigningMetadata(bundleID: bid, teamID: team, cdHash: cdHash, isAdHocSigned: isAdHoc)
    }

    public static func makeFinderExtensionTrustAnchor(hostBundleURL: URL = Bundle.main.bundleURL) -> PinnedBundleTrustAnchor? {
        guard let selfMeta = currentProcessSigningMetadata() else { return nil }
        let appexURL = hostBundleURL.appendingPathComponent("Contents/PlugIns/OclixFinderSync.appex")
        let hashes = readAllSliceCDHashes(at: appexURL)
        guard !hashes.isEmpty else { return nil }
        let expectedExec = appexURL
            .appendingPathComponent("Contents/MacOS/OclixFinderSync")
            .resolvingSymlinksInPath()
            .path
        return PinnedBundleTrustAnchor(
            expectedBundleID: OclixIPC.finderExtensionBundleIdentifier,
            expectedCanonicalExecPath: expectedExec,
            trustedCDHashes: hashes,
            requiredTeamID: selfMeta.teamID,
            selfIsAdHoc: selfMeta.isAdHocSigned
        )
    }

    public static func makeHostAppTrustAnchor(extensionBundleURL: URL = Bundle.main.bundleURL) -> PinnedBundleTrustAnchor? {
        guard let selfMeta = currentProcessSigningMetadata() else { return nil }
        let hostAppURL = extensionBundleURL
            .deletingLastPathComponent() // PlugIns
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // Oclix.app
        let hashes = readAllSliceCDHashes(at: hostAppURL)
        guard !hashes.isEmpty else { return nil }
        let expectedExec = hostAppURL
            .appendingPathComponent("Contents/MacOS/Oclix")
            .resolvingSymlinksInPath()
            .path
        return PinnedBundleTrustAnchor(
            expectedBundleID: OclixIPC.hostBundleIdentifier,
            expectedCanonicalExecPath: expectedExec,
            trustedCDHashes: hashes,
            requiredTeamID: selfMeta.teamID,
            selfIsAdHoc: selfMeta.isAdHocSigned
        )
    }

    public static func makeSameHostAppTrustAnchor(hostBundleURL: URL = Bundle.main.bundleURL) -> PinnedBundleTrustAnchor? {
        guard let selfMeta = currentProcessSigningMetadata() else { return nil }
        let hashes = readAllSliceCDHashes(at: hostBundleURL)
        guard !hashes.isEmpty else { return nil }
        let expectedExec = hostBundleURL
            .appendingPathComponent("Contents/MacOS/Oclix")
            .resolvingSymlinksInPath()
            .path
        return PinnedBundleTrustAnchor(
            expectedBundleID: OclixIPC.hostBundleIdentifier,
            expectedCanonicalExecPath: expectedExec,
            trustedCDHashes: hashes,
            requiredTeamID: selfMeta.teamID,
            selfIsAdHoc: selfMeta.isAdHocSigned
        )
    }

    public static func isAuthorizedFinderExtension(peer: IPCPeerIdentity, hostBundleURL: URL = Bundle.main.bundleURL) -> Bool {
        makeFinderExtensionTrustAnchor(hostBundleURL: hostBundleURL)?.matches(peer) ?? false
    }

    public static func isAuthorizedHostApp(serverPeer: IPCPeerIdentity, extensionBundleURL: URL = Bundle.main.bundleURL) -> Bool {
        makeHostAppTrustAnchor(extensionBundleURL: extensionBundleURL)?.matches(serverPeer) ?? false
    }

    public static func isAuthorizedSameHostApp(peer: IPCPeerIdentity, hostBundleURL: URL = Bundle.main.bundleURL) -> Bool {
        makeSameHostAppTrustAnchor(hostBundleURL: hostBundleURL)?.matches(peer) ?? false
    }
}

// MARK: - Length-Prefixed Framing Helpers

private enum IPCFraming {
    static let maxMessageBytes = 1_048_576 // 1 MiB

    static func writeFrame(_ data: Data, to fd: Int32) -> Bool {
        guard data.count <= maxMessageBytes else { return false }
        var lengthBE = UInt32(data.count).bigEndian
        let headerWritten = withUnsafeBytes(of: &lengthBE) { raw in
            writeAll(fd: fd, bytes: raw.baseAddress!, count: 4)
        }
        guard headerWritten else { return false }
        return data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return data.isEmpty }
            return writeAll(fd: fd, bytes: base, count: data.count)
        }
    }

    static func readFrame(from fd: Int32) -> Data? {
        var lengthBE: UInt32 = 0
        let headerRead = withUnsafeMutableBytes(of: &lengthBE) { raw in
            readExact(fd: fd, buffer: raw.baseAddress!, count: 4)
        }
        guard headerRead else { return nil }
        let length = Int(UInt32(bigEndian: lengthBE))
        guard length > 0, length <= maxMessageBytes else { return nil }

        var payload = Data(count: length)
        let ok = payload.withUnsafeMutableBytes { raw in
            readExact(fd: fd, buffer: raw.baseAddress!, count: length)
        }
        return ok ? payload : nil
    }

    private static func writeAll(fd: Int32, bytes: UnsafeRawPointer, count: Int) -> Bool {
        var sent = 0
        while sent < count {
            let n = Darwin.send(fd, bytes.advanced(by: sent), count - sent, 0)
            if n <= 0 {
                if errno == EINTR { continue }
                return false
            }
            sent += n
        }
        return true
    }

    private static func readExact(fd: Int32, buffer: UnsafeMutableRawPointer, count: Int) -> Bool {
        var got = 0
        while got < count {
            let n = Darwin.recv(fd, buffer.advanced(by: got), count - got, 0)
            if n <= 0 {
                if n < 0 && errno == EINTR { continue }
                return false
            }
            got += n
        }
        return true
    }

    static func applyTimeouts(fd: Int32, milliseconds: Int = 5000) {
        let clampedMs = max(50, milliseconds)
        var tv = timeval(
            tv_sec: clampedMs / 1000,
            tv_usec: __darwin_suseconds_t((clampedMs % 1000) * 1000)
        )
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
    }

    static func applyTimeouts(fd: Int32, seconds: Int) {
        applyTimeouts(fd: fd, milliseconds: seconds * 1000)
    }

    static func makeSockAddr(path: String) -> (sockaddr_un, socklen_t)? {
        let utf8 = Array(path.utf8)
        var addr = sockaddr_un()
        let maxPathLen = MemoryLayout.size(ofValue: addr.sun_path)
        guard utf8.count < maxPathLen else { return nil }
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutablePointer(to: &addr.sun_path) { tuplePtr in
            tuplePtr.withMemoryRebound(to: CChar.self, capacity: maxPathLen) { cPtr in
                for i in 0..<utf8.count {
                    cPtr[i] = CChar(bitPattern: utf8[i])
                }
                cPtr[utf8.count] = 0
            }
        }
        return (addr, socklen_t(MemoryLayout<sockaddr_un>.size))
    }
}

// MARK: - Authenticated IPC Server (Hosted in Oclix.app)

public final class OclixIPCServer: @unchecked Sendable {
    public typealias PeerVerifier = @Sendable (IPCPeerIdentity) -> Bool

    private struct DedupEntry: Codable {
        enum State: String, Codable {
            case inProgress
            case completed
        }
        let recordedAt: Date
        var state: State
        var accepted: Bool
        var reason: String?
    }

    private final class LazyTrustAnchor: @unchecked Sendable {
        private let lock = NSLock()
        private let builder: @Sendable () -> IPCPeerAuthenticator.PinnedBundleTrustAnchor?
        private var resolved = false
        private var cached: IPCPeerAuthenticator.PinnedBundleTrustAnchor?

        init(builder: @escaping @Sendable () -> IPCPeerAuthenticator.PinnedBundleTrustAnchor?) {
            self.builder = builder
        }

        func anchor() -> IPCPeerAuthenticator.PinnedBundleTrustAnchor? {
            lock.lock()
            defer { lock.unlock() }
            if !resolved {
                cached = builder()
                resolved = true
            }
            return cached
        }
    }

    public let socketPath: String
    private let dedupFileURL: URL?
    private let peerVerifier: PeerVerifier
    private let handoffPeerVerifier: PeerVerifier
    private let snapshotProvider: @Sendable () -> FinderMenuSnapshot
    private let actionHandler: @Sendable (FinderActionRequest) -> (accepted: Bool, reason: String?)
    private let handoffHandler: (@Sendable ([String]) -> (accepted: Bool, reason: String?))?
    private let activateHandler: (@Sendable () -> (accepted: Bool, reason: String?))?
    public var onServerStoppedUnexpectedly: (@Sendable (String) -> Void)?

    private let stateLock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var boundInode: (dev: dev_t, ino: ino_t)?
    private var isRunning = false
    private var seenRequests: [UUID: DedupEntry] = [:]
    private var dedupGeneration: UInt64 = 0
    private var lastPersistedDedupGeneration: UInt64 = 0
    private var dedupStoreCorrupted = false
    private var verifiedPeerCache: [Data: (peer: IPCPeerIdentity, expiresAt: Date)] = [:]

    private let concurrencyLimiter = DispatchSemaphore(value: 16)
    private let acceptQueue = DispatchQueue(label: "io.github.6667084.oclix.ipc.accept", qos: .userInitiated)
    private let clientQueue = DispatchQueue(label: "io.github.6667084.oclix.ipc.client", qos: .userInitiated, attributes: .concurrent)
    private let dedupIOQueue = DispatchQueue(label: "io.github.6667084.oclix.ipc.dedup-io", qos: .utility)

    public var isDedupStoreCorrupted: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return dedupStoreCorrupted
    }

    public init(
        socketPath: String = OclixIPC.defaultSocketPath(),
        dedupFileURL: URL? = SharedConfigStore().baseDirectory.appendingPathComponent("ipc-dedup.json"),
        peerVerifier: PeerVerifier? = nil,
        handoffPeerVerifier: PeerVerifier? = nil,
        snapshotProvider: @escaping @Sendable () -> FinderMenuSnapshot,
        actionHandler: @escaping @Sendable (FinderActionRequest) -> (accepted: Bool, reason: String?),
        handoffHandler: (@Sendable ([String]) -> (accepted: Bool, reason: String?))? = nil,
        activateHandler: (@Sendable () -> (accepted: Bool, reason: String?))? = nil
    ) {
        self.socketPath = socketPath
        self.dedupFileURL = dedupFileURL
        // Pin trust anchors lazily off the caller thread (warmed asynchronously right after init)
        // so cold startup never stalls the main thread running 6x SecStaticCodeCheckValidity.
        if let customPeer = peerVerifier {
            self.peerVerifier = customPeer
        } else {
            let extBox = LazyTrustAnchor { IPCPeerAuthenticator.makeFinderExtensionTrustAnchor() }
            self.peerVerifier = { peer in extBox.anchor()?.matches(peer) ?? false }
            DispatchQueue.global(qos: .userInitiated).async { _ = extBox.anchor() }
        }
        if let customHandoff = handoffPeerVerifier {
            self.handoffPeerVerifier = customHandoff
        } else {
            let hostBox = LazyTrustAnchor { IPCPeerAuthenticator.makeSameHostAppTrustAnchor() }
            self.handoffPeerVerifier = { peer in hostBox.anchor()?.matches(peer) ?? false }
            DispatchQueue.global(qos: .userInitiated).async { _ = hostBox.anchor() }
        }
        self.snapshotProvider = snapshotProvider
        self.actionHandler = actionHandler
        self.handoffHandler = handoffHandler
        self.activateHandler = activateHandler
        let loadedDedup = Self.loadPersistedDedup(from: dedupFileURL)
        self.seenRequests = loadedDedup.entries
        self.dedupStoreCorrupted = loadedDedup.corrupted
    }

    /// Explicitly resets a previously corrupted replay-protection store after backup preservation.
    @discardableResult
    public func resetCorruptedDedupStore() -> Bool {
        stateLock.lock()
        seenRequests.removeAll()
        dedupStoreCorrupted = false
        let snapshot = seenRequests
        stateLock.unlock()
        return dedupIOQueue.sync {
            Self.savePersistedDedup(snapshot, to: dedupFileURL)
        }
    }

    deinit {
        stop()
    }

    @discardableResult
    public func startWithStatus() -> IPCServerStartResult {
        stateLock.lock()
        if isRunning {
            stateLock.unlock()
            return .started
        }
        stateLock.unlock()

        let pathCheck = OclixIPC.validateSocketPathLength(socketPath)
        guard pathCheck.valid, let sockAddr = IPCFraming.makeSockAddr(path: socketPath) else {
            return .socketPathTooLong(
                path: socketPath,
                byteCount: pathCheck.byteCount,
                maxBytes: OclixIPC.maxUnixSocketPathBytes
            )
        }

        let parentDir = URL(fileURLWithPath: socketPath).deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: parentDir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )

        var addr = sockAddr.0
        let addrLen = sockAddr.1

        unlink(socketPath)
        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            return .bindFailed("socket() failed: \(String(cString: strerror(errno)))")
        }

        // Prevent child processes (e.g. ProcessRunner / shell actions) from inheriting the IPC socket FD.
        _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)

        // CRITICAL: Set SO_NOSIGPIPE on the listening socket so every accepted client FD inherits it
        // immediately from the kernel — even if a peer disconnects before accept()/setsockopt() runs!
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

        let existingFlags = Darwin.fcntl(fd, F_GETFL, 0)
        if existingFlags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, existingFlags | O_NONBLOCK)
        }

        let bindRC = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, addrLen)
            }
        }
        guard bindRC == 0 else {
            let errMsg = String(cString: strerror(errno))
            Darwin.close(fd)
            return .bindFailed("bind() failed: \(errMsg)")
        }
        Darwin.chmod(socketPath, 0o600)

        var st = stat()
        let inode: (dev: dev_t, ino: ino_t)? = (lstat(socketPath, &st) == 0) ? (st.st_dev, st.st_ino) : nil

        guard Darwin.listen(fd, 128) == 0 else {
            let errMsg = String(cString: strerror(errno))
            Darwin.close(fd)
            unlink(socketPath)
            return .bindFailed("listen() failed: \(errMsg)")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: acceptQueue)
        source.setEventHandler { [weak self] in
            self?.drainIncomingConnections(listenFD: fd)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }

        stateLock.lock()
        listenFD = fd
        acceptSource = source
        boundInode = inode
        isRunning = true
        stateLock.unlock()

        source.resume()
        return .started
    }

    @discardableResult
    public func start() -> Bool {
        startWithStatus().isStarted
    }

    public func stop() {
        stateLock.lock()
        let source = acceptSource
        let fd = listenFD
        let ownedInode = boundInode
        acceptSource = nil
        listenFD = -1
        boundInode = nil
        isRunning = false
        verifiedPeerCache.removeAll()
        stateLock.unlock()

        if let source {
            // Cancel handler owns Darwin.close(fd) safely on acceptQueue (zero cross-thread FD reuse race)
            source.cancel()
        } else if fd >= 0 {
            Darwin.close(fd)
        }
        if let expected = ownedInode {
            var current = stat()
            if lstat(socketPath, &current) == 0,
               current.st_dev == expected.dev,
               current.st_ino == expected.ino {
                unlink(socketPath)
            }
        }
    }

    private func drainIncomingConnections(listenFD: Int32) {
        while true {
            stateLock.lock()
            let active = isRunning && self.listenFD == listenFD
            stateLock.unlock()
            if !active { return }

            let clientFD = Darwin.accept(listenFD, nil, nil)
            if clientFD < 0 {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK {
                    return
                }
                if err == EINTR || err == ECONNABORTED || err == ECONNRESET || err == EPROTO {
                    continue
                }
                if err == EMFILE || err == ENFILE || err == ENOBUFS || err == ENOMEM {
                    return
                }
                // Fatal non-transient accept error: reset running state and notify host for recovery
                let reason = String(cString: strerror(err))
                stop()
                onServerStoppedUnexpectedly?(reason)
                return
            }

            _ = Darwin.fcntl(clientFD, F_SETFD, FD_CLOEXEC)

            // Ensure accepted client socket is blocking with explicit send/recv timeouts
            let cFlags = Darwin.fcntl(clientFD, F_GETFL, 0)
            if cFlags >= 0 && (cFlags & O_NONBLOCK) != 0 {
                _ = Darwin.fcntl(clientFD, F_SETFL, cFlags & ~O_NONBLOCK)
            }

            if concurrencyLimiter.wait(timeout: .now() + 0.5) == .timedOut {
                Darwin.close(clientFD)
                continue
            }

            clientQueue.async { [weak self] in
                guard let self else {
                    Darwin.close(clientFD)
                    return
                }
                defer { self.concurrencyLimiter.signal() }
                self.handleClient(fd: clientFD)
            }
        }
    }

    private func inspectPeerWithCache(socketFD: Int32) -> (peer: IPCPeerIdentity, tokenKey: Data?)? {
        let localPeerTokenOpt: Int32 = 0x006 // LOCAL_PEERTOKEN
        var token = audit_token_t()
        var tokenLen = socklen_t(MemoryLayout<audit_token_t>.size)
        guard getsockopt(socketFD, SOL_LOCAL, localPeerTokenOpt, &token, &tokenLen) == 0,
              Int(tokenLen) == MemoryLayout<audit_token_t>.size else {
            return nil
        }
        let tokenKey = Data(bytes: &token, count: MemoryLayout<audit_token_t>.size)
        let now = Date()
        stateLock.lock()
        if let entry = verifiedPeerCache[tokenKey], entry.expiresAt > now {
            let cachedPeer = entry.peer
            stateLock.unlock()
            if Darwin.kill(cachedPeer.pid, 0) == 0 {
                return (cachedPeer, nil) // Already cached
            }
            stateLock.lock()
            verifiedPeerCache.removeValue(forKey: tokenKey)
            stateLock.unlock()
        } else {
            stateLock.unlock()
        }

        guard let peer = IPCPeerAuthenticator.inspectPeerViaKernel(socketFD: socketFD)
                ?? IPCPeerAuthenticator.inspectPeer(socketFD: socketFD) else {
            return nil
        }
        return (peer, tokenKey)
    }

    private func cacheAuthorizedPeer(_ peer: IPCPeerIdentity, tokenKey: Data) {
        let now = Date()
        stateLock.lock()
        if verifiedPeerCache.count >= 32 {
            verifiedPeerCache = verifiedPeerCache.filter { $0.value.expiresAt > now }
            if verifiedPeerCache.count >= 32,
               let oldestKey = verifiedPeerCache.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                verifiedPeerCache.removeValue(forKey: oldestKey)
            }
        }
        verifiedPeerCache[tokenKey] = (peer, now.addingTimeInterval(60))
        stateLock.unlock()
    }

    private func handleClient(fd: Int32) {
        defer { Darwin.close(fd) }
        IPCFraming.applyTimeouts(fd: fd, seconds: 5)

        guard let inspected = inspectPeerWithCache(socketFD: fd) else {
            sendResponse(.unauthorized, to: fd)
            Darwin.shutdown(fd, SHUT_WR)
            return
        }
        let peer = inspected.peer
        let isFinderExt = peerVerifier(peer)
        let isSameHost = handoffPeerVerifier(peer)
        guard isFinderExt || isSameHost else {
            sendResponse(.unauthorized, to: fd)
            Darwin.shutdown(fd, SHUT_WR)
            return
        }
        // Only cache peers that PASSED authorization (prevents untrusted same-UID cache pollution)
        if let tokenKey = inspected.tokenKey {
            cacheAuthorizedPeer(peer, tokenKey: tokenKey)
        }

        guard let frame = IPCFraming.readFrame(from: fd) else { return }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        guard let request = try? dec.decode(OclixIPCEnvelopeRequest.self, from: frame) else {
            sendResponse(.ack(accepted: false, reason: "Malformed IPC request"), to: fd)
            return
        }

        switch request {
        case .fetchSnapshot:
            guard isFinderExt else {
                sendResponse(.unauthorized, to: fd)
                return
            }
            let snap = snapshotProvider()
            sendResponse(.snapshot(snap), to: fd)

        case .executeAction(let actionReq):
            guard isFinderExt else {
                sendResponse(.unauthorized, to: fd)
                return
            }
            // `.openSettings` is a safe, non-destructive navigation action: execute idempotently without
            // replay-lock rejection so cold-start retries never falsely bounce as duplicates.
            if actionReq.command == .openSettings {
                let outcome = actionHandler(actionReq)
                sendResponse(.ack(accepted: outcome.accepted, reason: outcome.reason), to: fd)
                return
            }
            switch reserveRequestID(actionReq.requestID, timestamp: actionReq.timestamp) {
            case .expired:
                sendResponse(.ack(accepted: false, reason: "Expired request"), to: fd)
                return
            case .duplicate(let prev):
                // Return deterministic outcome for duplicates instead of ambiguous refusal
                if prev.state == .inProgress {
                    sendResponse(.ack(accepted: false, reason: "Request already in progress"), to: fd)
                } else {
                    sendResponse(.ack(accepted: false, reason: "Duplicate request (previous accepted=\(prev.accepted))"), to: fd)
                }
                return
            case .persistFailed(let why):
                sendResponse(.ack(accepted: false, reason: why), to: fd)
                return
            case .reserved:
                break
            }
            let outcome = actionHandler(actionReq)
            updateRecordedOutcome(requestID: actionReq.requestID, accepted: outcome.accepted, reason: outcome.reason)
            sendResponse(.ack(accepted: outcome.accepted, reason: outcome.reason), to: fd)

        case .handoffURLs(let reqID, let urls):
            guard isSameHost, let handoffHandler else {
                sendResponse(.unauthorized, to: fd)
                return
            }
            switch reserveRequestID(reqID, timestamp: Date()) {
            case .duplicate(let prev):
                if prev.state == .inProgress {
                    // Wait briefly for in-flight primary handoff to settle before returning final outcome
                    let settled = waitForInProgressSettlement(requestID: reqID, maxWaitSeconds: 2.5)
                    sendResponse(.ack(accepted: settled.accepted, reason: settled.reason), to: fd)
                } else {
                    // Idempotent retry: if already accepted, confirm ACK without re-executing!
                    sendResponse(.ack(accepted: prev.accepted, reason: prev.reason), to: fd)
                }
                return
            case .expired, .persistFailed:
                sendResponse(.ack(accepted: false, reason: "Handoff replay state error"), to: fd)
                return
            case .reserved:
                break
            }
            let outcome = handoffHandler(urls)
            updateRecordedOutcome(requestID: reqID, accepted: outcome.accepted, reason: outcome.reason)
            sendResponse(.ack(accepted: outcome.accepted, reason: outcome.reason), to: fd)

        case .activateDashboard:
            guard isSameHost || isFinderExt else {
                sendResponse(.unauthorized, to: fd)
                return
            }
            if let activateHandler {
                let outcome = activateHandler()
                sendResponse(.ack(accepted: outcome.accepted, reason: outcome.reason), to: fd)
            } else {
                sendResponse(.ack(accepted: true, reason: nil), to: fd)
            }
        }
    }

    private enum ReservationStatus {
        case reserved
        case expired
        case duplicate(DedupEntry)
        case persistFailed(String)
    }

    private func reserveRequestID(_ requestID: UUID, timestamp: Date) -> ReservationStatus {
        let now = Date()
        guard abs(now.timeIntervalSince(timestamp)) <= OclixIPC.maxRequestSkewSeconds else {
            return .expired
        }

        stateLock.lock()
        if dedupStoreCorrupted {
            stateLock.unlock()
            return .persistFailed("Replay protection store is corrupted; refusing non-idempotent request")
        }

        let cutoff = now.addingTimeInterval(-OclixIPC.maxRequestSkewSeconds * 3)
        seenRequests = seenRequests.filter { $0.value.recordedAt >= cutoff }
        if let existing = seenRequests[requestID] {
            stateLock.unlock()
            return .duplicate(existing)
        }
        seenRequests[requestID] = DedupEntry(recordedAt: now, state: .inProgress, accepted: false, reason: "In progress")
        dedupGeneration &+= 1
        let targetGen = dedupGeneration
        stateLock.unlock()

        // Serialize disk persistence using monotonic generation and latest live snapshot under stateLock
        // so an earlier async write can NEVER overwrite a newer reservation!
        let saved = dedupIOQueue.sync {
            self.persistLatestDedupIfNeeded(minGeneration: targetGen)
        }
        if !saved {
            stateLock.lock()
            seenRequests.removeValue(forKey: requestID)
            dedupGeneration &+= 1
            stateLock.unlock()
            return .persistFailed("Failed to persist replay protection state")
        }
        return .reserved
    }

    private func updateRecordedOutcome(requestID: UUID, accepted: Bool, reason: String?) {
        stateLock.lock()
        var targetGen: UInt64?
        if var entry = seenRequests[requestID] {
            entry.state = .completed
            entry.accepted = accepted
            entry.reason = reason
            seenRequests[requestID] = entry
            dedupGeneration &+= 1
            targetGen = dedupGeneration
        }
        stateLock.unlock()
        if let targetGen {
            dedupIOQueue.async { [weak self] in
                _ = self?.persistLatestDedupIfNeeded(minGeneration: targetGen)
            }
        }
    }

    /// Must be called strictly on `dedupIOQueue`. Always reads the freshest state under `stateLock`
    /// and skips redundant writes when a newer generation has already been flushed to disk.
    private func persistLatestDedupIfNeeded(minGeneration: UInt64) -> Bool {
        if lastPersistedDedupGeneration >= minGeneration {
            return true
        }
        stateLock.lock()
        let latestSnapshot = seenRequests
        let latestGen = dedupGeneration
        stateLock.unlock()

        let ok = Self.savePersistedDedup(latestSnapshot, to: dedupFileURL)
        if ok {
            lastPersistedDedupGeneration = max(lastPersistedDedupGeneration, latestGen)
        }
        return ok
    }

    private static func loadPersistedDedup(from url: URL?) -> (entries: [UUID: DedupEntry], corrupted: Bool) {
        guard let url, FileManager.default.fileExists(atPath: url.path) else { return ([:], false) }
        do {
            let data = try Data(contentsOf: url)
            let dec = JSONDecoder()
            dec.dateDecodingStrategy = .iso8601
            let raw = try dec.decode([String: DedupEntry].self, from: data)
            let cutoff = Date().addingTimeInterval(-OclixIPC.maxRequestSkewSeconds * 3)
            var out: [UUID: DedupEntry] = [:]
            for (k, v) in raw where v.recordedAt >= cutoff {
                if let id = UUID(uuidString: k) {
                    out[id] = v
                }
            }
            return (out, false)
        } catch {
            // Preserve corrupted dedup file and fail closed rather than silently resetting replay table
            let backup = url.deletingLastPathComponent().appendingPathComponent("ipc-dedup.corrupted.\(Int(Date().timeIntervalSince1970)).json")
            try? FileManager.default.copyItem(at: url, to: backup)
            return ([:], true)
        }
    }

    private static func savePersistedDedup(_ entries: [UUID: DedupEntry], to url: URL?) -> Bool {
        guard let url else { return true }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let dict = Dictionary(uniqueKeysWithValues: entries.map { ($0.key.uuidString, $0.value) })
        do {
            let parent = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            let data = try enc.encode(dict)
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private func waitForInProgressSettlement(requestID: UUID, maxWaitSeconds: TimeInterval) -> (accepted: Bool, reason: String?) {
        let deadline = Date().addingTimeInterval(maxWaitSeconds)
        while Date() < deadline {
            stateLock.lock()
            let entry = seenRequests[requestID]
            stateLock.unlock()
            if let entry, entry.state == .completed {
                return (entry.accepted, entry.reason)
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return (false, "Handoff still in progress")
    }

    private func sendResponse(_ response: OclixIPCEnvelopeResponse, to fd: Int32) {
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        if let data = try? enc.encode(response) {
            _ = IPCFraming.writeFrame(data, to: fd)
        }
    }
}

// MARK: - Mutually Authenticated IPC Client (Used by OclixFinderSync.appex & Secondary Oclix Instance)

public final class OclixIPCClient: Sendable {
    public typealias ServerVerifier = @Sendable (IPCPeerIdentity) -> Bool

    public let socketPath: String
    private let serverVerifier: ServerVerifier
    private let useKernelInspection: Bool

    public init(
        socketPath: String = OclixIPC.defaultSocketPath(),
        serverVerifier: ServerVerifier? = nil,
        useKernelInspection: Bool? = nil
    ) {
        self.socketPath = socketPath
        if let custom = serverVerifier {
            self.serverVerifier = custom
            self.useKernelInspection = useKernelInspection ?? false
        } else {
            // Default path is used by sandboxed `OclixFinderSync.appex`:
            // strictly use zero-disk-read kernel inspection + sandbox-safe host verification!
            self.serverVerifier = IPCPeerAuthenticator.makeSandboxSafeHostVerifier()
            self.useKernelInspection = useKernelInspection ?? true
        }
    }

    public func fetchSnapshot(timeoutMilliseconds: Int = 5000) -> FinderMenuSnapshot? {
        guard case .snapshot(let snap) = send(.fetchSnapshot, timeoutMilliseconds: timeoutMilliseconds) else {
            return nil
        }
        return snap
    }

    public func fetchSnapshotDetailed(timeoutMilliseconds: Int = 5000) -> (snapshot: FinderMenuSnapshot?, unauthorized: Bool) {
        switch send(.fetchSnapshot, timeoutMilliseconds: timeoutMilliseconds) {
        case .snapshot(let snap):
            return (snap, false)
        case .unauthorized:
            return (nil, true)
        case .ack, .none:
            return (nil, false)
        }
    }

    public func sendAction(_ request: FinderActionRequest, timeoutMilliseconds: Int = 5000) -> (delivered: Bool, accepted: Bool, reason: String?) {
        let res = sendActionDetailed(request, timeoutMilliseconds: timeoutMilliseconds)
        return (res.delivered, res.accepted, res.reason)
    }

    public func sendActionDetailed(_ request: FinderActionRequest, timeoutMilliseconds: Int = 5000) -> (delivered: Bool, accepted: Bool, unauthorized: Bool, reason: String?) {
        switch send(.executeAction(request), timeoutMilliseconds: timeoutMilliseconds) {
        case .ack(let accepted, let reason):
            return (true, accepted, false, reason)
        case .unauthorized:
            return (true, false, true, "Unauthorized peer")
        case .snapshot, .none:
            return (false, false, false, "Host app unreachable or untrusted server")
        }
    }

    public func handoffURLs(_ urls: [String], requestID: UUID = UUID()) -> (delivered: Bool, accepted: Bool, reason: String?) {
        switch send(.handoffURLs(requestID: requestID, urls: urls)) {
        case .ack(let accepted, let reason):
            return (true, accepted, reason)
        case .unauthorized:
            return (true, false, "Unauthorized peer")
        case .snapshot, .none:
            return (false, false, "Primary host instance unreachable or untrusted")
        }
    }

    public func activateDashboard() -> Bool {
        if case .ack(let accepted, _) = send(.activateDashboard) {
            return accepted
        }
        return false
    }

    private func send(_ request: OclixIPCEnvelopeRequest, timeoutMilliseconds: Int = 5000) -> OclixIPCEnvelopeResponse? {
        guard let sockAddr = IPCFraming.makeSockAddr(path: socketPath) else {
            return nil
        }
        var addr = sockAddr.0
        let addrLen = sockAddr.1

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { Darwin.close(fd) }
        _ = Darwin.fcntl(fd, F_SETFD, FD_CLOEXEC)

        let deadline = CFAbsoluteTimeGetCurrent() + Double(max(50, timeoutMilliseconds)) / 1000.0
        IPCFraming.applyTimeouts(fd: fd, milliseconds: timeoutMilliseconds)

        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, addrLen)
            }
        }
        guard rc == 0 else { return nil }

        // Enforce remaining wall-clock budget before blocking on send/recv
        let remainingAfterConnectMs = Int(((deadline - CFAbsoluteTimeGetCurrent()) * 1000).rounded())
        guard remainingAfterConnectMs > 10 else { return nil }

        // Mutual authentication BEFORE transmitting any data:
        // Use zero-disk-read kernel csops_audittoken inside App Sandbox (and fast fallback outside).
        let serverPeer: IPCPeerIdentity?
        if useKernelInspection {
            serverPeer = IPCPeerAuthenticator.inspectPeerViaKernel(socketFD: fd)
        } else {
            serverPeer = IPCPeerAuthenticator.inspectPeerViaKernel(socketFD: fd)
                ?? IPCPeerAuthenticator.inspectPeer(socketFD: fd)
        }
        guard let serverPeer, serverVerifier(serverPeer) else {
            return nil
        }

        let remainingBeforeSendMs = Int(((deadline - CFAbsoluteTimeGetCurrent()) * 1000).rounded())
        guard remainingBeforeSendMs > 10 else { return nil }
        IPCFraming.applyTimeouts(fd: fd, milliseconds: remainingBeforeSendMs)

        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        guard let payload = try? enc.encode(request) else {
            return nil
        }
        guard IPCFraming.writeFrame(payload, to: fd) else { return nil }

        let remainingBeforeReadMs = Int(((deadline - CFAbsoluteTimeGetCurrent()) * 1000).rounded())
        guard remainingBeforeReadMs > 10 else { return nil }
        IPCFraming.applyTimeouts(fd: fd, milliseconds: remainingBeforeReadMs)

        guard let replyData = IPCFraming.readFrame(from: fd) else {
            return nil
        }

        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(OclixIPCEnvelopeResponse.self, from: replyData)
    }
}
