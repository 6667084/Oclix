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

    /// Deferred selection binding avoids AppKit NSOutlineView publishing @Published changes
    /// synchronously inside SwiftUI's view update cycle (`Publishing changes from within view updates`).
    private var sidebarSelection: Binding<DashboardTab> {
        Binding(
            get: { router.selectedDashboardTab },
            set: { next in
                guard next != router.selectedDashboardTab else { return }
                Task { @MainActor in
                    router.selectedDashboardTab = next
                }
            }
        )
    }

    public var body: some View {
        NavigationSplitView {
            List(selection: sidebarSelection) {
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
                OverviewPanelView(coordinator: coordinator, router: router, permissions: permissions, updater: updater)
            case .history:
                HistoryView(coordinator: coordinator)
            case .vocabulary:
                VocabularyView(coordinator: coordinator)
            case .permissions:
                OnboardingPermissionView(coordinator: coordinator)
            case .settings:
                SettingsView(coordinator: coordinator, router: router, selectedTab: $router.selectedSettingsTab)
            }
        }
        .frame(minWidth: 820, minHeight: 540)
        .task {
            let pair = coordinator.preferredTranslationCheckPair
            await permissions.refreshAll(
                force: false,
                translationSource: pair.source,
                translationTarget: pair.target
            )
        }
    }
}

private struct OverviewPanelView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var router: WindowRouter
    @ObservedObject var permissions: PermissionManager
    @ObservedObject var updater: UpdateManager
    @State private var copiedRecentID: UUID? = nil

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
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("Oclix")
                                .font(.system(size: 22, weight: .bold))
                            Text("v\(OclixVersion.current)")
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        Text(L10n.tr("app.tagline", language: lang))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await updater.checkForUpdates(userInitiated: true, language: lang) }
                    } label: {
                        Label(L10n.tr("update.check_now", language: lang), systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .fixedSize()
                    .disabled(updater.state.isBusy)
                }

                // Unified Update Status Banner (checking / upToDate / failed / available / manual)
                overviewUpdateBanner

                // Quick actions grid (concise labels prevent truncation across EN & ZH)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 12) {
                    actionTile(
                        title: L10n.tr("overview.action.unified", language: lang),
                        shortcut: coordinator.settings.shortcuts[.unifiedCapture]?.displayString ?? "",
                        symbol: "viewfinder",
                        tint: .blue,
                        disabled: !(coordinator.settings.enableOCRModule || coordinator.settings.enableTranslationModule)
                    ) {
                        coordinator.triggerCapture(mode: .unifiedToolbar)
                    }

                    actionTile(
                        title: L10n.tr("menu.capture_ocr", language: lang),
                        shortcut: coordinator.settings.shortcuts[.captureOCR]?.displayString ?? "",
                        symbol: "text.viewfinder",
                        tint: .indigo,
                        disabled: !coordinator.settings.enableOCRModule
                    ) {
                        coordinator.triggerCapture(mode: .directOCR)
                    }

                    actionTile(
                        title: L10n.tr("menu.capture_translate", language: lang),
                        shortcut: coordinator.settings.shortcuts[.captureTranslate]?.displayString ?? "",
                        symbol: "translate",
                        tint: .green,
                        disabled: !coordinator.settings.enableTranslationModule
                    ) {
                        coordinator.triggerCapture(mode: .directTranslate)
                    }

                    actionTile(
                        title: L10n.tr("menu.clipboard_ocr", language: lang),
                        shortcut: coordinator.settings.shortcuts[.clipboardOCR]?.displayString ?? "",
                        symbol: "doc.on.clipboard",
                        tint: .orange,
                        disabled: !coordinator.settings.enableOCRModule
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
                                let isCopied = copiedRecentID == rec.id
                                HStack {
                                    Image(systemName: rec.kind == .translation ? "translate" : (rec.kind == .qrCode ? "qrcode" : "text.viewfinder"))
                                        .foregroundStyle(.secondary)
                                    Text((rec.resultText ?? rec.sourceText).replacingOccurrences(of: "\n", with: " "))
                                        .lineLimit(1)
                                        .font(.system(size: 13))
                                    Spacer()
                                    Button(L10n.tr(isCopied ? "common.copied" : "common.copy", language: lang)) {
                                        let pb = NSPasteboard.general
                                        pb.clearContents()
                                        pb.setString(rec.resultText ?? rec.sourceText, forType: .string)
                                        copiedRecentID = rec.id
                                        Task { @MainActor in
                                            try? await Task.sleep(for: .seconds(1.5))
                                            if copiedRecentID == rec.id { copiedRecentID = nil }
                                        }
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                        .padding(6)
                    }
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    @ViewBuilder
    private var overviewUpdateBanner: some View {
        switch updater.state {
        case .idle:
            EmptyView()
        case .checking:
            GroupBox {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("update.checking", language: lang))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(6)
            }
        case .upToDate(let ver, let checkedAt):
            GroupBox {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text(L10n.tr("update.up_to_date", language: lang, ver))
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text(checkedAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(6)
            }
        case .failed(let msg, let retryInfo):
            GroupBox {
                HStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.title3)
                        .foregroundStyle(.orange)
                    Text(L10n.tr("update.failed", language: lang, msg))
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L10n.tr("common.retry", language: lang)) {
                        if let retryInfo {
                            updater.installUpdateAndRestart(retryInfo, language: lang)
                        } else {
                            Task { await updater.checkForUpdates(userInitiated: true, language: lang) }
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(6)
            }
        case .manualUpdateAvailable(let ver, let pageURL, let reason):
            GroupBox {
                HStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.title2)
                        .foregroundStyle(.orange)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("update.manual_only_title", language: lang, ver.description))
                            .font(.headline)
                        Text(L10n.tr("update.manual_only_desc", language: lang, reason))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Link(L10n.tr("update.view_release", language: lang), destination: pageURL)
                        .buttonStyle(.borderedProminent)
                }
                .padding(6)
            }
        case .updateAvailable(let update),
             .downloading(let update, _, _, _),
             .verifying(let update),
             .installingAndRestarting(let update):
            GroupBox {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("update.available_title", language: lang, update.version.description))
                                .font(.headline)
                            Text(L10n.tr("update.available_desc", language: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if case .downloading = updater.state {
                            Button(L10n.tr("update.cancel_download", language: lang)) {
                                updater.cancelOngoingUpdate()
                            }
                            .buttonStyle(.bordered)
                        } else {
                            Button(L10n.tr("update.install_restart", language: lang, update.version.description)) {
                                updater.installUpdateAndRestart(update, language: lang)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(updater.state.isBusy)
                        }
                    }

                    switch updater.state {
                    case .downloading(let info, let progress, _, _):
                        ProgressView(value: progress) {
                            Text(L10n.tr("update.downloading", language: lang, info.dmgAssetName, Int((progress * 100).rounded())))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case .verifying:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("update.verifying", language: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    case .installingAndRestarting:
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("update.installing", language: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    default:
                        EmptyView()
                    }
                }
                .padding(6)
            }
        }
    }

    private var needsOfflineLanguagePack: Bool {
        coordinator.settings.enableTranslationModule && coordinator.settings.translation.engine == .appleOffline
    }

    private var requiredPermissionChecks: [Bool] {
        let s = permissions.snapshot
        var checks: [Bool] = []
        if coordinator.settings.enableOCRModule || coordinator.settings.enableTranslationModule {
            checks.append(s.screenRecordingGranted)
        }
        if coordinator.settings.enableTranslationModule {
            checks.append(s.accessibilityGranted)
        }
        if coordinator.settings.enableRightClickModule {
            checks.append(s.finderExtensionEnabled)
        }
        if needsOfflineLanguagePack {
            checks.append(s.zhEnTranslationStatus == .installed)
        }
        return checks
    }

    private var allReady: Bool {
        guard permissions.snapshot.hasCompletedInitialCheck else { return false }
        return requiredPermissionChecks.allSatisfy { $0 }
    }

    private var permissionSummary: String {
        let s = permissions.snapshot
        if !s.hasCompletedInitialCheck && permissions.isRefreshing {
            return L10n.tr("perm.status.checking", language: lang)
        }
        let checks = requiredPermissionChecks
        let readyCount = checks.filter { $0 }.count
        return "\(readyCount) / \(checks.count) \(L10n.tr("perm.status.granted", language: lang))"
    }

    private func actionTile(
        title: String,
        shortcut: String,
        symbol: String,
        tint: Color,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(disabled ? .secondary : tint)
                    .frame(width: 36, height: 36)
                    .background((disabled ? Color.secondary : tint).opacity(0.14), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(disabled ? .secondary : .primary)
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
            .opacity(disabled ? 0.55 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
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
            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .accessibilityLabel(title)
        }
    }
}
