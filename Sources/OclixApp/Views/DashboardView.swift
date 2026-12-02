import AppKit
import OclixCore
import SwiftUI

public struct DashboardView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject public var router: WindowRouter
    @ObservedObject private var permissions = PermissionManager.shared

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        NavigationSplitView {
            List(selection: $router.selectedDashboardTab) {
                Section("Oclix") {
                    Label(L10n.tr("nav.overview", language: lang), systemImage: "rectangle.grid.2x2")
                        .tag(DashboardTab.overview)
                    Label(L10n.tr("nav.history", language: lang), systemImage: "clock.arrow.circlepath")
                        .tag(DashboardTab.history)
                    Label(L10n.tr("nav.vocabulary", language: lang), systemImage: "star.square.on.square")
                        .tag(DashboardTab.vocabulary)
                    Label(L10n.tr("nav.permissions", language: lang), systemImage: "checkmark.shield")
                        .tag(DashboardTab.permissions)
                    Label(L10n.tr("nav.settings", language: lang), systemImage: "gearshape")
                        .tag(DashboardTab.settings)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 175, ideal: 195, max: 230)
        } detail: {
            switch router.selectedDashboardTab {
            case .overview:
                OverviewPanelView(coordinator: coordinator, router: router, permissions: permissions)
            case .history:
                HistoryView(coordinator: coordinator)
            case .vocabulary:
                VocabularyView(coordinator: coordinator)
            case .permissions:
                OnboardingPermissionView(coordinator: coordinator)
            case .settings:
                SettingsView(coordinator: coordinator, selectedTab: $router.selectedSettingsTab)
            }
        }
        .frame(minWidth: 820, minHeight: 540)
        .task {
            await permissions.refreshAll()
        }
    }
}

private struct OverviewPanelView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var router: WindowRouter
    @ObservedObject var permissions: PermissionManager

    private var lang: AppLanguage { coordinator.settings.language }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Header
                HStack(alignment: .center, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(LinearGradient(colors: [.blue, .cyan], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 52, height: 52)
                        Image(systemName: "eye.circle.fill")
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Oclix")
                            .font(.system(size: 22, weight: .bold))
                        Text(L10n.tr("app.tagline", language: lang))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }

                // Quick actions grid
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    actionTile(
                        title: L10n.tr("menu.unified_capture", language: lang),
                        shortcut: coordinator.settings.shortcuts[.unifiedCapture]?.displayString ?? "",
                        symbol: "viewfinder",
                        tint: .blue
                    ) {
                        coordinator.triggerCapture(mode: .unifiedToolbar)
                    }

                    actionTile(
                        title: L10n.tr("menu.capture_ocr", language: lang),
                        shortcut: coordinator.settings.shortcuts[.captureOCR]?.displayString ?? "",
                        symbol: "text.viewfinder",
                        tint: .indigo
                    ) {
                        coordinator.triggerCapture(mode: .directOCR)
                    }

                    actionTile(
                        title: L10n.tr("menu.capture_translate", language: lang),
                        shortcut: coordinator.settings.shortcuts[.captureTranslate]?.displayString ?? "",
                        symbol: "translate",
                        tint: .green
                    ) {
                        coordinator.triggerCapture(mode: .directTranslate)
                    }

                    actionTile(
                        title: L10n.tr("menu.clipboard_ocr", language: lang),
                        shortcut: coordinator.settings.shortcuts[.clipboardOCR]?.displayString ?? "",
                        symbol: "doc.on.clipboard",
                        tint: .orange
                    ) {
                        coordinator.triggerClipboardOCR()
                    }
                }

                // Module Switches
                GroupBox {
                    VStack(spacing: 12) {
                        moduleRow(
                            title: L10n.tr("module.rightclick", language: lang),
                            desc: L10n.tr("module.rightclick.desc", language: lang),
                            symbol: "cursorarrow.click.2",
                            isOn: Binding(
                                get: { coordinator.settings.enableRightClickModule },
                                set: { val in coordinator.updateSettings { $0.enableRightClickModule = val } }
                            )
                        )
                        Divider()
                        moduleRow(
                            title: L10n.tr("module.ocr", language: lang),
                            desc: L10n.tr("module.ocr.desc", language: lang),
                            symbol: "text.viewfinder",
                            isOn: Binding(
                                get: { coordinator.settings.enableOCRModule },
                                set: { val in coordinator.updateSettings { $0.enableOCRModule = val } }
                            )
                        )
                        Divider()
                        moduleRow(
                            title: L10n.tr("module.translation", language: lang),
                            desc: L10n.tr("module.translation.desc", language: lang),
                            symbol: "translate",
                            isOn: Binding(
                                get: { coordinator.settings.enableTranslationModule },
                                set: { val in coordinator.updateSettings { $0.enableTranslationModule = val } }
                            )
                        )
                    }
                    .padding(6)
                }

                // Permission Quick Health Banner
                GroupBox {
                    HStack(spacing: 12) {
                        Image(systemName: allReady ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .font(.title2)
                            .foregroundStyle(allReady ? .green : .orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("perm.title", language: lang))
                                .font(.headline)
                            Text(permissionSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(L10n.tr("nav.permissions", language: lang)) {
                            router.selectedDashboardTab = .permissions
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(6)
                }

                // Recent items preview
                if !coordinator.history.isEmpty {
                    GroupBox(L10n.tr("menu.recent_history", language: lang)) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(coordinator.history.prefix(4)) { rec in
                                HStack {
                                    Image(systemName: rec.kind == .translation ? "translate" : (rec.kind == .qrCode ? "qrcode" : "text.viewfinder"))
                                        .foregroundStyle(.secondary)
                                    Text((rec.resultText ?? rec.sourceText).replacingOccurrences(of: "\n", with: " "))
                                        .lineLimit(1)
                                        .font(.system(size: 13))
                                    Spacer()
                                    Button(L10n.tr("common.copy", language: lang)) {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(rec.resultText ?? rec.sourceText, forType: .string)
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .padding(24)
        }
    }

    private var allReady: Bool {
        permissions.snapshot.screenRecordingGranted
            && permissions.snapshot.accessibilityGranted
            && permissions.snapshot.finderExtensionEnabled
            && permissions.snapshot.zhEnTranslationStatus == .installed
    }

    private var permissionSummary: String {
        let s = permissions.snapshot
        let readyCount = [
            s.screenRecordingGranted,
            s.accessibilityGranted,
            s.finderExtensionEnabled,
            s.zhEnTranslationStatus == .installed
        ].filter { $0 }.count
        return "\(readyCount) / 4 \(L10n.tr("perm.status.granted", language: lang))"
    }

    private func actionTile(title: String, shortcut: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 36, height: 36)
                    .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !shortcut.isEmpty {
                        Text(shortcut)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    private func moduleRow(title: String, desc: String, symbol: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(isOn.wrappedValue ? Color.accentColor : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(desc).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("", isOn: isOn).labelsHidden().toggleStyle(.switch)
        }
    }
}
