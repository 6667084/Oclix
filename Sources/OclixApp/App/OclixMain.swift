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
    private var coordinator: AppCoordinator!
    private var router: WindowRouter!
    private var statusBarController: StatusBarController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminateOlderInstancesIfNeeded()

        coordinator = AppCoordinator.shared
        router = WindowRouter(coordinator: coordinator)
        statusBarController = StatusBarController(coordinator: coordinator, router: router)

        // Register AppleEvent handler for oclix:// URLs
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURLEvent(_:withReplyEvent:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL)
        )

        coordinator.bootstrap()

        // Show onboarding/permissions check on very first run
        if !coordinator.settings.hasCompletedOnboarding {
            router.openDashboard(tab: .permissions)
            coordinator.updateSettings { $0.hasCompletedOnboarding = true }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            router.openDashboard(tab: .overview)
        }
        return true
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if url.scheme?.lowercased() == "oclix" {
                coordinator.handleURL(url)
            } else if url.isFileURL {
                Task { @MainActor in
                    await coordinator.performOCR(fileURLs: [url])
                }
            }
        }
    }

    @objc private func handleGetURLEvent(_ event: NSAppleEventDescriptor, withReplyEvent replyEvent: NSAppleEventDescriptor) {
        guard let urlStr = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
              let url = URL(string: urlStr) else { return }
        coordinator.handleURL(url)
    }

    private func terminateOlderInstancesIfNeeded() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let currentPID = ProcessInfo.processInfo.processIdentifier
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) where running.processIdentifier != currentPID {
            running.terminate()
        }
    }
}
