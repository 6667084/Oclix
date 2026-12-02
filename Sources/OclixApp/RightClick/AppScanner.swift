import AppKit
import Foundation
import OclixCore

public enum AppScanner {
    /// Scans macOS for installed apps from PresetCatalog (terminals, IDEs, editors, notes, design tools).
    @MainActor
    public static func scanInstalledPresets(existing: [ExternalAppItem] = []) -> [ExternalAppItem] {
        var result = existing
        var existingBundleIDs = Set(existing.map(\.bundleIdentifier))
        var existingPaths = Set(existing.map(\.appPath))
        let fm = FileManager.default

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
                for path in preset.candidatePaths where fm.fileExists(atPath: path) {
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

        return result
    }
}
