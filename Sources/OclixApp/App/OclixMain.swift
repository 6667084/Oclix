import AppKit
import Foundation
import OclixCore

@main
struct OclixApplicationEntry {
    static func main() {
        // Never allow a broken Unix socket or subprocess pipe to terminate the desktop app with SIGPIPE
        Darwin.signal(SIGPIPE, SIG_IGN)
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
    private var awaitingSecondaryAppleEvent = false
    private var secondaryFinalizeWorkItem: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        installStandardMainMenu()

        let args = CommandLine.arguments
        let isPostUpdate = args.contains("--post-update")
        let ackFilePath = value(after: "--update-ack-file", in: args)
        let updateTxID = value(after: "--update-tx-id", in: args)

        // Atomic cross-process single-instance lock (never bypassed by --post-update).
        var acquiredLock = instanceLock.tryAcquire()
        if !acquiredLock && isPostUpdate {
            for _ in 0..<60 {
                Thread.sleep(forTimeInterval: 0.1)
                if instanceLock.tryAcquire() {
                    acquiredLock = true
                    break
                }
            }
            if !acquiredLock {
                // CRITICAL: `--post-update` MUST NEVER hand off silently without writing ACK;
                // exit non-zero so the updater knows the new instance failed to take ownership cleanly.
                exit(1)
            }
        }

        if !acquiredLock {
            if !pendingStartupURLs.isEmpty {
                completeSecondaryHandoffAndExit()
                return
            }
            // Wait briefly (0.30s) on the RunLoop so late-arriving AppleEvents (`application(_:open:)`)
            // are captured before forwarding or activating the primary instance's dashboard!
            awaitingSecondaryAppleEvent = true
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor [weak self] in
                    self?.completeSecondaryHandoffAndExit()
                }
            }
            secondaryFinalizeWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.30, execute: work)
            return
        }

        becomePrimaryInstance(isPostUpdate: isPostUpdate, ackFilePath: ackFilePath, updateTxID: updateTxID)
    }

    private func becomePrimaryInstance(isPostUpdate: Bool, ackFilePath: String?, updateTxID: String?) {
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
        coord.onActivateDashboardRequested = { [weak winRouter] in
            winRouter?.openDashboard(tab: nil)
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

        // Show onboarding on first run ONLY when settings are healthy AND no legacy key migration warning is pending;
        // jump directly to the relevant recovery tab if config corruption or legacy key warning is active!
        if coord.hasUnrecoveredCorruptedSettings {
            winRouter.selectedSettingsTab = .backup
            winRouter.openDashboard(tab: .settings)
        } else if coord.legacyMigrationWarning != nil {
            winRouter.selectedSettingsTab = .translation
            winRouter.openDashboard(tab: .settings)
        } else if !coord.settings.hasCompletedOnboarding {
            winRouter.openDashboard(tab: .permissions)
            coord.updateSettings { $0.hasCompletedOnboarding = true }
        }
    }

    private func completeSecondaryHandoffAndExit() {
        awaitingSecondaryAppleEvent = false
        secondaryFinalizeWorkItem?.cancel()
        secondaryFinalizeWorkItem = nil

        let urls = pendingStartupURLs
        pendingStartupURLs.removeAll()

        let handedOff = handOffToPrimaryInstanceWithRetry(urls: urls)
        if handedOff {
            NSApp.terminate(nil)
            return
        }
        if instanceLock.tryAcquire() {
            pendingStartupURLs = urls
            becomePrimaryInstance(isPostUpdate: false, ackFilePath: nil, updateTxID: nil)
            return
        }
        if !urls.isEmpty {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Oclix"
            alert.informativeText = "Another Oclix instance is already running (possibly from a different install path) and could not accept the forwarded request. Please open the active Oclix instance directly."
            alert.runModal()
        }
        NSApp.terminate(nil)
    }

    func applicationWillTerminate(_ notification: Notification) {
        router?.notifyWindowClosing()
        coordinator?.shutdown()
        instanceLock.release()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            router?.openDashboard(tab: nil)
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if awaitingSecondaryAppleEvent {
            pendingStartupURLs.append(contentsOf: urls)
            completeSecondaryHandoffAndExit()
            return
        }
        guard let coord = coordinator else {
            pendingStartupURLs.append(contentsOf: urls)
            return
        }
        dispatchIncomingURLs(urls, coordinator: coord)
    }

    /// Installs standard App, Edit (⌘Z/⇧⌘Z/⌘X/⌘C/⌘V/⌘A), and Window (⌘W/⌘M) menus so standard macOS
    /// text editing and window shortcuts work reliably in Settings, OCR Editor, History, and Popups.
    private func installStandardMainMenu() {
        let mainMenu = NSMenu()

        // 1. Application menu
        let appMenuItem = NSMenuItem()
        mainMenu.addItem(appMenuItem)
        let appMenu = NSMenu(title: "Oclix")
        let prefsItem = NSMenuItem(title: "Settings…", action: #selector(handleMenuOpenSettings), keyEquivalent: ",")
        prefsItem.target = self
        appMenu.addItem(prefsItem)
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Hide Oclix", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        let hideOthers = NSMenuItem(title: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        hideOthers.keyEquivalentModifierMask = [.command, .option]
        appMenu.addItem(hideOthers)
        appMenu.addItem(NSMenuItem(title: "Show All", action: #selector(NSApplication.unhideAllApplications(_:)), keyEquivalent: ""))
        appMenu.addItem(.separator())
        appMenu.addItem(NSMenuItem(title: "Quit Oclix", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        appMenuItem.submenu = appMenu

        // 2. Edit menu (Responder-chain dispatched so every TextField, SecureField, TextEditor & selectable Text works)
        let editMenuItem = NSMenuItem()
        mainMenu.addItem(editMenuItem)
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(NSMenuItem(title: "Undo", action: Selector(("undo:")), keyEquivalent: "z"))
        let redoItem = NSMenuItem(title: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        redoItem.keyEquivalentModifierMask = [.command, .shift]
        editMenu.addItem(redoItem)
        editMenu.addItem(.separator())
        editMenu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x"))
        editMenu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c"))
        editMenu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v"))
        editMenu.addItem(NSMenuItem(title: "Delete", action: #selector(NSText.delete(_:)), keyEquivalent: ""))
        editMenu.addItem(NSMenuItem(title: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a"))
        editMenuItem.submenu = editMenu

        // 3. Window menu
        let windowMenuItem = NSMenuItem()
        mainMenu.addItem(windowMenuItem)
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        windowMenu.addItem(NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"))
        windowMenuItem.submenu = windowMenu

        NSApp.mainMenu = mainMenu
        NSApp.windowsMenu = windowMenu
    }

    @objc private func handleMenuOpenSettings() {
        router?.openDashboard(tab: .settings)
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
        let client = OclixIPCClient(
            socketPath: OclixIPC.defaultSocketPath(),
            serverVerifier: { IPCPeerAuthenticator.isAuthorizedSameHostApp(peer: $0) },
            useKernelInspection: false
        )

        if urls.isEmpty {
            // Explicitly tell the LSUIElement primary instance to open/show its dashboard window!
            for _ in 0..<5 {
                if client.activateDashboard() {
                    activateExistingPrimary()
                    return true
                }
                Thread.sleep(forTimeInterval: 0.08)
            }
            // Return false so caller can try acquiring the instance lock in case the primary just exited;
            // if the primary is still alive, caller falls through and activates it cleanly.
            activateExistingPrimary()
            return false
        }

        let rawStrings = urls.map(\.absoluteString)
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
            Thread.sleep(forTimeInterval: 0.08)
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
