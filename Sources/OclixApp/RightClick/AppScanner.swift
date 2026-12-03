import AppKit
import Foundation
import OclixCore

public enum AppScanner {
    /// Scans macOS off the main thread for installed apps from PresetCatalog (including `~/Applications`
    /// and JetBrains Toolbox directories), and refreshes stale paths for existing entries when moved.
    public static func scanInstalledPresetsAsync(
        existing: [ExternalAppItem] = []
    ) async -> (apps: [ExternalAppItem], addedCount: Int) {
        await Task.detached(priority: .userInitiated) {
            scanInstalledPresetsSync(existing: existing)
        }.value
    }

    public static func scanInstalledPresets(existing: [ExternalAppItem] = []) -> [ExternalAppItem] {
        scanInstalledPresetsSync(existing: existing).apps
    }

    private static func scanInstalledPresetsSync(
        existing: [ExternalAppItem]
    ) -> (apps: [ExternalAppItem], addedCount: Int) {
        let fm = FileManager.default
        let userAppsDir = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        var result = existing

        // Refresh broken paths on existing entries when LaunchServices knows the new location
        for idx in result.indices {
            if !fm.fileExists(atPath: result[idx].appPath),
               !result[idx].bundleIdentifier.isEmpty,
               let relocated = NSWorkspace.shared.urlForApplication(withBundleIdentifier: result[idx].bundleIdentifier) {
                result[idx].appPath = relocated.path
            }
        }

        var existingBundleIDs = Set(result.map(\.bundleIdentifier))
        var existingPaths = Set(result.map(\.appPath))
        var addedCount = 0

        for preset in PresetCatalog.knownApps {
            var resolvedURL: URL?
            var resolvedBundleID = preset.bundleIdentifiers.first ?? ""

            for bid in preset.bundleIdentifiers {
                if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bid) {
                    resolvedURL = url
                    resolvedBundleID = bid
                    break
                }
            }

            if resolvedURL == nil {
                var expandedCandidates = preset.candidatePaths
                for path in preset.candidatePaths where path.hasPrefix("/Applications/") {
                    let appName = String(path.dropFirst("/Applications/".count))
                    expandedCandidates.append("\(userAppsDir)/\(appName)")
                    expandedCandidates.append("\(userAppsDir)/JetBrains Toolbox/\(appName)")
                }
                for path in expandedCandidates where fm.fileExists(atPath: path) {
                    resolvedURL = URL(fileURLWithPath: path)
                    if let bundle = Bundle(url: URL(fileURLWithPath: path)), let bid = bundle.bundleIdentifier {
                        resolvedBundleID = bid
                    }
                    break
                }
            }

            guard let appURL = resolvedURL else { continue }
            if existingBundleIDs.contains(resolvedBundleID) || existingPaths.contains(appURL.path) {
                continue
            }

            existingBundleIDs.insert(resolvedBundleID)
            existingPaths.insert(appURL.path)
            addedCount += 1

            result.append(ExternalAppItem(
                name: preset.name,
                bundleIdentifier: resolvedBundleID,
                appPath: appURL.path,
                category: preset.category,
                isTerminal: preset.isTerminal,
                terminalOpenMode: preset.isTerminal ? .automatic : .selectedTarget,
                placement: preset.defaultPlacement,
                isEnabled: true,
                symbolName: preset.symbolName
            ))
        }

        return (result, addedCount)
    }
}

/// Thread-safe in-memory icon & existence cache so SwiftUI views never hit LaunchServices or disk I/O
/// synchronously inside `body`, and coalesces completion publishes to eliminate per-row redraw storms.
@MainActor
public final class AppIconCache: ObservableObject {
    public static let shared = AppIconCache()

    private let cache = NSCache<NSString, NSImage>()
    private var existenceCache: [String: Bool] = [:]
    private var inFlight = Set<String>()
    private var pendingPublishTask: Task<Void, Never>?
    private let fallbackIcon: NSImage
    @Published public private(set) var revision: UInt = 0

    private init() {
        cache.countLimit = 128
        self.fallbackIcon = NSImage(systemSymbolName: "app.dashed", accessibilityDescription: nil)
            ?? NSImage(size: NSSize(width: 20, height: 20))
    }

    public func icon(forPath path: String) -> NSImage {
        let key = path as NSString
        if let hit = cache.object(forKey: key) {
            return hit
        }
        ensureLoaded(path: path)
        return fallbackIcon
    }

    public func exists(forPath path: String) -> Bool {
        if let cached = existenceCache[path] {
            return cached
        }
        ensureLoaded(path: path)
        return true
    }

    public func invalidate(path: String? = nil) {
        if let path {
            cache.removeObject(forKey: path as NSString)
            existenceCache.removeValue(forKey: path)
        } else {
            cache.removeAllObjects()
            existenceCache.removeAll()
        }
        scheduleCoalescedPublish()
    }

    private func ensureLoaded(path: String) {
        guard !inFlight.contains(path) else { return }
        inFlight.insert(path)
        Task.detached(priority: .utility) { [weak self] in
            let exists = FileManager.default.fileExists(atPath: path)
            let img = NSWorkspace.shared.icon(forFile: path)
            img.size = NSSize(width: 20, height: 20)
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.cache.setObject(img, forKey: path as NSString)
                self.existenceCache[path] = exists
                self.inFlight.remove(path)
                self.scheduleCoalescedPublish()
            }
        }
    }

    private func scheduleCoalescedPublish() {
        guard pendingPublishTask == nil else { return }
        pendingPublishTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(30))
            guard let self else { return }
            self.pendingPublishTask = nil
            self.revision &+= 1
        }
    }
}
