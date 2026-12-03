import AppKit
import Foundation
import OclixCore
import SwiftUI

/// Single flat navigation model for the entire Oclix window.
/// Eliminates nested horizontal tab bars and guarantees every section stays directly clickable at any window size.
public enum AppRoute: String, CaseIterable, Identifiable, Sendable {
    // Workspace
    case overview
    case history
    case vocabulary
    case permissions

    // Settings
    case general
    case rightClick
    case ocr
    case translation
    case shortcuts
    case backup

    public var id: String { rawValue }

    public static let workspaceRoutes: [AppRoute] = [.overview, .history, .vocabulary]
    public static let settingsRoutes: [AppRoute] = [.general, .permissions, .rightClick, .translation, .ocr, .shortcuts, .backup]

    public var symbolName: String {
        switch self {
        case .overview: return "rectangle.grid.2x2"
        case .history: return "clock"
        case .vocabulary: return "star"
        case .permissions: return "checkmark.shield"
        case .general: return "gearshape"
        case .rightClick: return "cursorarrow.click.2"
        case .ocr: return "text.viewfinder"
        case .translation: return "translate"
        case .shortcuts: return "command"
        case .backup: return "arrow.triangle.2.circlepath"
        }
    }

    public var titleKey: String {
        switch self {
        case .overview: return "nav.overview"
        case .history: return "nav.history"
        case .vocabulary: return "nav.vocabulary"
        case .permissions: return "nav.permissions"
        case .general: return "settings.general"
        case .rightClick: return "settings.rightclick"
        case .ocr: return "settings.ocr"
        case .translation: return "settings.translation"
        case .shortcuts: return "settings.shortcuts"
        case .backup: return "settings.backup"
        }
    }

    public func localizedTitle(language: AppLanguage) -> String {
        L10n.tr(titleKey, language: language)
    }
}

@MainActor
public final class WindowRouter: NSObject, ObservableObject, NSWindowDelegate {
    @Published public var selectedRoute: AppRoute = .overview

    private var closeHandlers: [UUID: () -> Void] = [:]
    private var dashboardWindow: NSWindow?
    private let coordinator: AppCoordinator

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
        super.init()

        coordinator.onOpenRoute = { [weak self] route in
            self?.open(route: route)
        }
    }

    public func open(route: AppRoute? = nil) {
        if let route {
            selectedRoute = route
        }

        if let existing = dashboardWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 620),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = "Oclix"
        window.titlebarAppearsTransparent = true
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 720, height: 500)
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

    @discardableResult
    public func registerCloseHandler(_ handler: @escaping () -> Void) -> UUID {
        let token = UUID()
        closeHandlers[token] = handler
        return token
    }

    public func unregisterCloseHandler(_ token: UUID?) {
        guard let token else { return }
        closeHandlers.removeValue(forKey: token)
    }

    public func notifyWindowClosing() {
        for handler in closeHandlers.values {
            handler()
        }
    }

    public func windowWillClose(_ notification: Notification) {
        notifyWindowClosing()
    }
}
