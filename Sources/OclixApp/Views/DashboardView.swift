import AppKit
import OclixCore
import SwiftUI

public struct DashboardView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject public var router: WindowRouter
    @ObservedObject private var permissions = PermissionManager.shared
    @ObservedObject private var updater = UpdateManager.shared

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
    }

    private var lang: AppLanguage { coordinator.settings.language }

    /// Deferred selection binding prevents NSOutlineView from publishing @Published mutations
    /// synchronously inside a SwiftUI view update pass.
    private var sidebarSelection: Binding<AppRoute> {
        Binding(
            get: { router.selectedRoute },
            set: { next in
                guard next != router.selectedRoute else { return }
                Task { @MainActor in
                    router.selectedRoute = next
                }
            }
        )
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
                Section {
                    ForEach(AppRoute.workspaceRoutes) { route in
                        sidebarRow(route)
                    }
                }

                Section(L10n.tr("nav.settings", language: lang)) {
                    ForEach(AppRoute.settingsRoutes) { route in
                        sidebarRow(route)
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
        } detail: {
            detailView
                .navigationTitle(router.selectedRoute.localizedTitle(language: lang))
        }
        .frame(minWidth: 720, minHeight: 500)
        .task {
            let pair = coordinator.preferredTranslationCheckPair
            await permissions.refreshAll(
                force: false,
                translationSource: pair.source,
                translationTarget: pair.target
            )
        }
    }

    private func sidebarRow(_ route: AppRoute) -> some View {
        Label(route.localizedTitle(language: lang), systemImage: route.symbolName)
            .tag(route)
            .accessibilityIdentifier("sidebar.\(route.rawValue)")
    }

    @ViewBuilder
    private var detailView: some View {
        switch router.selectedRoute {
        case .overview:
            OverviewView(coordinator: coordinator, router: router, permissions: permissions, updater: updater)
        case .history:
            HistoryView(coordinator: coordinator)
        case .vocabulary:
            VocabularyView(coordinator: coordinator)
        case .permissions:
            PermissionsView(coordinator: coordinator)
        case .general:
            GeneralSettingsView(coordinator: coordinator)
        case .rightClick:
            RightClickSettingsView(coordinator: coordinator)
        case .ocr:
            OCRSettingsView(coordinator: coordinator, router: router)
        case .translation:
            TranslationSettingsView(coordinator: coordinator, router: router)
        case .shortcuts:
            ShortcutsSettingsView(coordinator: coordinator, router: router)
        case .backup:
            BackupAndUpdateView(coordinator: coordinator)
        }
    }
}
