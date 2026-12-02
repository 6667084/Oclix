import AppKit
import Foundation
import OclixCore

@main
struct OclixApplicationEntry {
    static func main() {
        let app = NSApplication.shared
        let delegate = OclixAppDelegate()
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class OclixAppDelegate: NSObject, NSApplicationDelegate {
    private let instanceLock = OclixInstanceLock()
    private var coordinator: AppCoordinator?
    private var router: WindowRouter?
    private var statusBarController: StatusBarController?
    private var pendingStartupURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let args = CommandLine.arguments
        let isPostUpdate = args.contains("--post-update")
        let ackFilePath = value(after: "--update-ack-file", in: args)
        let updateTxID = value(after: "--update-tx-id", in: args)

        // Atomic cross-process single-instance lock (never bypassed by --post-update).
        var acquiredLock = instanceLock.tryAcquire()
        if !acquiredLock && isPostUpdate {
            for _ in 0..<40 {
                Thread.sleep(forTimeInterval: 0.1)
                if instanceLock.tryAcquire() {
                    acquiredLock = true
                    break
                }
            }
        }

        if !acquiredLock {
            // Secondary instance: reliably hand off pending URLs/files via mutually authenticated IPC with retries;
            // if primary exited mid-race, try acquiring the lock and become primary instead of dropping requests!
            let handedOff = handOffToPrimaryInstanceWithRetry(urls: pendingStartupURLs)
            if handedOff {
                pendingStartupURLs.removeAll()
                NSApp.terminate(nil)
                return
            }
            if instanceLock.tryAcquire() {
                acquiredLock = true
            } else {
                if !pendingStartupURLs.isEmpty {
                    let alert = NSAlert()
                    alert.alertStyle = .warning
                    alert.messageText = "Oclix"
                    alert.informativeText = "Another Oclix instance is already running (possibly from a different install path) and could not accept the forwarded request. Please open the active Oclix instance directly."
                    alert.runModal()
                }
                pendingStartupURLs.removeAll()
                NSApp.terminate(nil)
                return
            }
        }

        let coord = AppCoordinator.shared
        let winRouter = WindowRouter(coordinator: coord)
        let statusBar = StatusBarController(coordinator: coord, router: winRouter)

        self.coordinator = coord
        self.router = winRouter
        self.statusBarController = statusBar

        coord.onHandoffURLsReceived = { [weak self, weak coord] urls in
            guard let self, let coord else { return }
            self.dispatchIncomingURLs(urls, coordinator: coord)
        }

        coord.bootstrap(launchedPostUpdate: isPostUpdate)

        // Write transaction-bound startup health ACK ONLY AFTER bootstrap succeeded AND essential services initialized
        if let ackPath = ackFilePath, !ackPath.isEmpty,
           let txID = updateTxID, !txID.isEmpty,
           coord.isEssentialServicesHealthy {
            let pid = ProcessInfo.processInfo.processIdentifier
            let token = "OK:\(txID):\(OclixVersion.current):\(pid)\n"
            try? Data(token.utf8).write(to: URL(fileURLWithPath: ackPath), options: .atomic)
        }

        // Drain any URLs delivered during cold startup (batching file URLs into one OCR request!)
        let queued = pendingStartupURLs
        pendingStartupURLs.removeAll()
        dispatchIncomingURLs(queued, coordinator: coord)

        // Show onboarding on first run ONLY when settings are healthy AND no legacy key migration warning is pending!
        if !coord.settings.hasCompletedOnboarding
            && !coord.hasUnrecoveredCorruptedSettings
            && coord.legacyMigrationWarning == nil {
            winRouter.openDashboard(tab: .permissions)
            coord.updateSettings { $0.hasCompletedOnboarding = true }
        } else if coord.hasUnrecoveredCorruptedSettings || coord.legacyMigrationWarning != nil {
            winRouter.openDashboard(tab: .settings)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator?.shutdown()
        instanceLock.release()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            router?.openDashboard(tab: .overview)
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let coord = coordinator else {
            pendingStartupURLs.append(contentsOf: urls)
            return
        }
        dispatchIncomingURLs(urls, coordinator: coord)
    }

    private func dispatchIncomingURLs(_ urls: [URL], coordinator: AppCoordinator) {
        var fileBatch: [URL] = []
        for url in urls {
            if url.scheme?.lowercased() == "oclix" {
                coordinator.handleURL(url)
            } else if url.isFileURL {
                fileBatch.append(url)
            }
        }
        if !fileBatch.isEmpty {
            coordinator.startFileOCR(fileURLs: fileBatch)
        }
    }

    private func handOffToPrimaryInstanceWithRetry(urls: [URL]) -> Bool {
        if urls.isEmpty {
            activateExistingPrimary()
            return true
        }

        let client = OclixIPCClient(
            socketPath: OclixIPC.defaultSocketPath(),
            serverVerifier: { IPCPeerAuthenticator.isAuthorizedSameHostApp(peer: $0) }
        )
        let rawStrings = urls.map(\.absoluteString)
        // Use ONE stable handoffID across all retry attempts so lost ACKs never execute twice!
        let handoffID = UUID()
        for _ in 0..<15 {
            let res = client.handoffURLs(rawStrings, requestID: handoffID)
            if res.delivered && res.accepted {
                activateExistingPrimary()
                return true
            }
            if res.delivered && !res.accepted {
                return false
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }

    private func activateExistingPrimary() {
        if let bundleID = Bundle.main.bundleIdentifier {
            let currentPID = ProcessInfo.processInfo.processIdentifier
            let existing = NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID)
                .filter { $0.processIdentifier != currentPID && !$0.isTerminated }
            existing.first?.activate()
        }
    }

    private func value(after flag: String, in args: [String]) -> String? {
        guard let idx = args.firstIndex(of: flag), idx + 1 < args.count else {
            return nil
        }
        return args[idx + 1]
    }
}
