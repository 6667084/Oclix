#!/usr/bin/env swift
import CryptoKit
import Foundation
import Security

/// Signs or verifies an Oclix DMG release asset using Ed25519 (`oclix-release-v2` JSON manifest),
/// cryptographically binding version, DMG filename, DMG SHA-256, AND all Mach-O slice CDHashes
/// of the embedded `Oclix.app` bundle inside the DMG.
///
/// Usage:
///   Sign  : swift scripts/sign_release_asset.swift <dmg-path> <version>
///   Verify: swift scripts/sign_release_asset.swift --verify <dmg-path> <version> [public-key-b64]

let pinnedPublicKeyB64 = "5N7qpSytdb0efnCem9WCReCZFRElClzIOyynrnNJLZY="

struct SignedReleaseManifest: Codable {
    let format: String
    let version: String
    let assetName: String
    let dmgSHA256: String
    let appCDHashes: [String]
    let signature: String
}

func computeSHA256Hex(at url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while autoreleasepool(invoking: {
        let chunk = handle.readData(ofLength: 65_536)
        if chunk.isEmpty { return false }
        hasher.update(data: chunk)
        return true
    }) {}
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func runSync(_ exec: String, _ args: [String]) throws -> (status: Int32, stdout: Data, stderr: Data) {
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: exec)
    proc.arguments = args
    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    try proc.run()
    try? outPipe.fileHandleForWriting.close()
    try? errPipe.fileHandleForWriting.close()
    var outData = Data()
    var errData = Data()
    let g = DispatchGroup()
    g.enter()
    DispatchQueue.global().async { outData = outPipe.fileHandleForReading.readDataToEndOfFile(); g.leave() }
    g.enter()
    DispatchQueue.global().async { errData = errPipe.fileHandleForReading.readDataToEndOfFile(); g.leave() }
    proc.waitUntilExit()
    g.wait()
    return (proc.terminationStatus, outData, errData)
}

func extractEmbeddedAppCDHashes(fromDMG dmgURL: URL) throws -> [String] {
    let attach = try runSync("/usr/bin/hdiutil", ["attach", "-nobrowse", "-readonly", "-plist", dmgURL.path])
    guard attach.status == 0,
          let plist = try PropertyListSerialization.propertyList(from: attach.stdout, format: nil) as? [String: Any],
          let entities = plist["system-entities"] as? [[String: Any]],
          let mp = entities.compactMap({ $0["mount-point"] as? String }).first(where: { !$0.isEmpty }) else {
        throw NSError(domain: "sign_release_asset", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to mount DMG \(dmgURL.path)"])
    }
    defer {
        _ = try? runSync("/usr/bin/hdiutil", ["detach", "-quiet", "-force", mp])
    }

    let appURL = URL(fileURLWithPath: mp).appendingPathComponent("Oclix.app")
    let cs = try runSync("/usr/bin/codesign", ["--verify", "--deep", "--strict", "--all-architectures", appURL.path])
    guard cs.status == 0 else {
        let msg = String(data: cs.stderr, encoding: .utf8) ?? "codesign failed"
        throw NSError(domain: "sign_release_asset", code: 2, userInfo: [NSLocalizedDescriptionKey: "Embedded Oclix.app codesign invalid: \(msg)"])
    }

    var hexSet = Set<String>()
    func readHash(arch: String?) {
        var sc: SecStaticCode?
        let rc: OSStatus
        if let arch {
            rc = SecStaticCodeCreateWithPathAndAttributes(appURL as CFURL, [], [kSecCodeAttributeArchitecture as String: arch] as CFDictionary, &sc)
        } else {
            rc = SecStaticCodeCreateWithPath(appURL as CFURL, [], &sc)
        }
        guard rc == errSecSuccess, let code = sc,
              SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess else { return }
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
              let dict = info as? [String: Any],
              let cdHash = dict[kSecCodeInfoUnique as String] as? Data else { return }
        hexSet.insert(cdHash.map { String(format: "%02x", $0) }.joined())
    }
    readHash(arch: nil)
    readHash(arch: "arm64")
    readHash(arch: "x86_64")

    guard !hexSet.isEmpty else {
        throw NSError(domain: "sign_release_asset", code: 3, userInfo: [NSLocalizedDescriptionKey: "No valid CDHashes found in Oclix.app"])
    }
    return hexSet.sorted()
}

func canonicalPayloadV2(version: String, assetName: String, dmgSHA256: String, appCDHashes: [String]) -> Data {
    let sorted = appCDHashes.map { $0.lowercased() }.sorted().joined(separator: ",")
    return Data("oclix-release-v2\n\(version)\n\(assetName)\n\(dmgSHA256.lowercased())\n\(sorted)\n".utf8)
}

let args = Array(CommandLine.arguments.dropFirst())

if args.first == "--verify" {
    guard args.count >= 3 else {
        fputs("Usage: sign_release_asset.swift --verify <dmg-path> <version> [public-key-b64]\n", stderr)
        exit(2)
    }
    let dmgURL = URL(fileURLWithPath: args[1])
    let version = args[2]
    let pubB64 = (args.count >= 4 && !args[3].isEmpty) ? args[3] : pinnedPublicKeyB64
    let sigURL = URL(fileURLWithPath: dmgURL.path + ".sig")

    guard FileManager.default.fileExists(atPath: dmgURL.path),
          FileManager.default.fileExists(atPath: sigURL.path) else {
        fputs("DMG or signature file missing: \(dmgURL.path)\n", stderr)
        exit(1)
    }
    guard let pubBytes = Data(base64Encoded: pubB64.trimmingCharacters(in: .whitespacesAndNewlines)),
          let pubKey = try? Curve25519.Signing.PublicKey(rawRepresentation: pubBytes),
          let sigData = try? Data(contentsOf: sigURL),
          let manifest = try? JSONDecoder().decode(SignedReleaseManifest.self, from: sigData),
          let sigBytes = Data(base64Encoded: manifest.signature.trimmingCharacters(in: .whitespacesAndNewlines)) else {
        fputs("Invalid public key or v2 manifest encoding in \(sigURL.lastPathComponent).\n", stderr)
        exit(1)
    }

    let actualSHA = try computeSHA256Hex(at: dmgURL)
    let actualCDHashes = try extractEmbeddedAppCDHashes(fromDMG: dmgURL)

    guard manifest.format == "oclix-release-v2",
          manifest.version == version,
          manifest.assetName == dmgURL.lastPathComponent,
          manifest.dmgSHA256.lowercased() == actualSHA.lowercased(),
          manifest.appCDHashes.map({ $0.lowercased() }).sorted() == actualCDHashes else {
        fputs("Manifest metadata, DMG SHA-256, or embedded Oclix.app CDHashes mismatch for \(dmgURL.lastPathComponent).\n", stderr)
        exit(1)
    }

    let payload = canonicalPayloadV2(version: manifest.version, assetName: manifest.assetName, dmgSHA256: manifest.dmgSHA256, appCDHashes: manifest.appCDHashes)
    guard pubKey.isValidSignature(sigBytes, for: payload) else {
        fputs("INVALID Ed25519 signature for \(dmgURL.lastPathComponent)\n", stderr)
        exit(1)
    }
    print("Verified Ed25519 v2 manifest OK: \(dmgURL.lastPathComponent) (v\(version), sha256=\(actualSHA.prefix(16))…, slices=\(actualCDHashes.count))")
    exit(0)
}

guard args.count >= 2 else {
    fputs("Usage: sign_release_asset.swift <dmg-path> <version>\n", stderr)
    exit(2)
}

let dmgURL = URL(fileURLWithPath: args[0])
let version = args[1]
let assetName = dmgURL.lastPathComponent

guard FileManager.default.fileExists(atPath: dmgURL.path) else {
    fputs("DMG not found: \(dmgURL.path)\n", stderr)
    exit(1)
}

let keyB64: String
if let envKey = ProcessInfo.processInfo.environment["OCLIX_UPDATE_ED25519_KEY_B64"]?.trimmingCharacters(in: .whitespacesAndNewlines),
   !envKey.isEmpty {
    keyB64 = envKey
} else {
    let localKeyURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/oclix-release/ed25519.key")
    guard let data = try? Data(contentsOf: localKeyURL),
          let str = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
          !str.isEmpty else {
        fputs("No Ed25519 release signing key found (set OCLIX_UPDATE_ED25519_KEY_B64 or create ~/.config/oclix-release/ed25519.key).\n", stderr)
        exit(1)
    }
    keyB64 = str
}

guard let keyBytes = Data(base64Encoded: keyB64),
      let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: keyBytes) else {
    fputs("Invalid Ed25519 private key format.\n", stderr)
    exit(1)
}

let sha256Hex = try computeSHA256Hex(at: dmgURL)
let appCDHashes = try extractEmbeddedAppCDHashes(fromDMG: dmgURL)
let payload = canonicalPayloadV2(version: version, assetName: assetName, dmgSHA256: sha256Hex, appCDHashes: appCDHashes)
let signature = try privateKey.signature(for: payload)

let manifest = SignedReleaseManifest(
    format: "oclix-release-v2",
    version: version,
    assetName: assetName,
    dmgSHA256: sha256Hex,
    appCDHashes: appCDHashes,
    signature: signature.base64EncodedString()
)
let enc = JSONEncoder()
enc.outputFormatting = [.prettyPrinted, .sortedKeys]
let outData = try enc.encode(manifest)
let sigURL = URL(fileURLWithPath: dmgURL.path + ".sig")
try outData.write(to: sigURL, options: .atomic)
print("Signed v2 manifest \(assetName) (sha256=\(sha256Hex.prefix(16))…, cdhashes=\(appCDHashes.count)) -> \(sigURL.lastPathComponent)")
