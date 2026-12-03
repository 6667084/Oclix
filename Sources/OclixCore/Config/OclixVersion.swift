import Darwin
import Foundation

/// Single source of truth for Oclix versioning across the GUI app, CLI, backups, and auto-updater.
public enum OclixVersion {
    /// Fallback semantic version updated cleanly with each release.
    public static let fallbackVersion = "1.4.2"
    public static let fallbackBuildNumber = "10402"

    /// Resolves the live bundle's CFBundleShortVersionString when running inside an `.app` or `.appex`,
    /// falling back to `fallbackVersion` when running via SwiftPM / CLI directly.
    public static var current: String {
        if let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
           !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return v.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return fallbackVersion
    }

    public static var buildNumber: String {
        if let b = Bundle.main.infoDictionary?["CFBundleVersion"] as? String,
           !b.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return b.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return fallbackBuildNumber
    }

    /// True when an x86_64 slice is running under Rosetta 2 on Apple Silicon hardware.
    public static var isRunningUnderRosetta: Bool {
        var translated: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let rc = sysctlbyname("sysctl.proc_translated", &translated, &size, nil, 0)
        return rc == 0 && translated == 1
    }

    /// True host CPU architecture (accurately returns `"arm64"` even when running under Rosetta 2).
    public static var currentArchitectureIdentifier: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return isRunningUnderRosetta ? "arm64" : "x86_64"
        #else
        return "universal"
        #endif
    }

    public static var currentArchitectureDisplayName: String {
        #if arch(arm64)
        return "Apple Silicon (arm64 Native)"
        #elseif arch(x86_64)
        return isRunningUnderRosetta ? "Apple Silicon (via Rosetta x86_64)" : "Intel (x86_64)"
        #else
        return "Universal"
        #endif
    }
}

/// Strict SemVer 2.0 comparator supporting optional leading `v` and pre-release suffixes.
public struct SemanticVersion: Comparable, Equatable, Hashable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: String?

    public init(major: Int, minor: Int, patch: Int, prerelease: String? = nil) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease?.isEmpty == true ? nil : prerelease
    }

    public init?(parsing raw: String) {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("v") || trimmed.hasPrefix("V") {
            trimmed.removeFirst()
        }
        // Strip build metadata (+...) if present
        if let plusIndex = trimmed.firstIndex(of: "+") {
            trimmed = String(trimmed[..<plusIndex])
        }
        let mainAndPre = trimmed.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        let coreParts = mainAndPre[0].split(separator: ".")
        guard coreParts.count >= 2, coreParts.count <= 3,
              let maj = Int(coreParts[0]), maj >= 0,
              let min = Int(coreParts[1]), min >= 0 else {
            return nil
        }
        let pat: Int
        if coreParts.count == 3 {
            guard let p = Int(coreParts[2]), p >= 0 else { return nil }
            pat = p
        } else {
            pat = 0
        }
        let pre: String? = mainAndPre.count > 1 ? String(mainAndPre[1]) : nil
        self.init(major: maj, minor: min, patch: pat, prerelease: pre)
    }

    public var description: String {
        if let pre = prerelease, !pre.isEmpty {
            return "\(major).\(minor).\(patch)-\(pre)"
        }
        return "\(major).\(minor).\(patch)"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }

        // Per SemVer 2.0: a release version (nil prerelease) has higher precedence than a pre-release
        switch (lhs.prerelease, rhs.prerelease) {
        case (nil, nil): return false
        case (nil, .some): return false
        case (.some, nil): return true
        case (.some(let a), .some(let b)):
            return comparePrerelease(a, b) < 0
        }
    }

    private static func comparePrerelease(_ a: String, _ b: String) -> Int {
        let aParts = a.split(separator: ".")
        let bParts = b.split(separator: ".")
        let count = max(aParts.count, bParts.count)
        for i in 0..<count {
            if i >= aParts.count { return -1 }
            if i >= bParts.count { return 1 }
            let sa = String(aParts[i])
            let sb = String(bParts[i])
            if sa == sb { continue }
            if let ia = Int(sa), let ib = Int(sb) {
                return ia < ib ? -1 : 1
            }
            if Int(sa) != nil { return -1 }
            if Int(sb) != nil { return 1 }
            return sa < sb ? -1 : 1
        }
        return 0
    }
}
