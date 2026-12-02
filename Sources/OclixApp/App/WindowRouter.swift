import AppKit
import Foundation
import SwiftUI

public enum DashboardTab: String, CaseIterable, Identifiable, Sendable {
    case overview
    case history
    case vocabulary
    case permissions
    case settings

    public var id: String { rawValue }
}

public enum SettingsTab: String, CaseIterable, Identifiable, Sendable {
    case general
    case modules
    case rightClick
    case ocr
    case translation
    case shortcuts
    case backup

    public var id: String { rawValue }
}

@MainActor
public final class WindowRouter: NSObject, ObservableObject, NSWindowDelegate {
    @Published public var selectedDashboardTab: DashboardTab = .overview
    @Published public var selectedSettingsTab: SettingsTab = .general

    public var onWindowWillClose: (() -> Void)?

    private var dashboardWindow: NSWindow?
    private let coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        super.init()

        coordinator.onOpenDashboardTab = { [weak self] tab in
            self?.openDashboard(tab: tab)
        }
        coordinator.onOpenSettingsTab = { [weak self] sTab in
            self?.selectedSettingsTab = sTab
            self?.openDashboard(tab: .settings)
        }
    }

    public func openDashboard(tab: DashboardTab? = nil) {
        if let tab {
            selectedDashboardTab = tab
        }

        if let existing = dashboardWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Oclix"
        window.titlebarAppearsTransparent = false
        window.minSize = NSSize(width: 820, height: 540)
        window.center()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(
            rootView: DashboardView(coordinator: coordinator, router: self)
        )

        self.dashboardWindow = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    public func notifyWindowClosing() {
        onWindowWillClose?()
    }

    public func windowWillClose(_ notification: Notification) {
        notifyWindowClosing()
    }
}
