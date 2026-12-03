import AppKit
import OclixCore
import SwiftUI

public struct OverviewView: View {
    @ObservedObject var coordinator: AppCoordinator
    @ObservedObject var router: WindowRouter
    @ObservedObject private var permissions = PermissionManager.shared
    @ObservedObject private var updater = UpdateManager.shared
    @State private var copiedRecentID: UUID? = nil

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                updateStrip

                // Quick actions
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                    actionTile(
                        id: "overview.action.unified",
                        title: L10n.tr("menu.unified_capture", language: lang),
                        shortcut: coordinator.settings.shortcuts[.unifiedCapture]?.displayString ?? "",
                        symbol: "viewfinder",
                        disabled: false
                    ) {
                        coordinator.triggerCapture(mode: .unifiedToolbar)
                    }

                    actionTile(
                        id: "overview.action.ocr",
                        title: L10n.tr("menu.capture_ocr", language: lang),
                        shortcut: coordinator.settings.shortcuts[.captureOCR]?.displayString ?? "",
                        symbol: "text.viewfinder",
                        disabled: !coordinator.settings.enableOCRModule
                    ) {
                        coordinator.triggerCapture(mode: .directOCR)
                    }

                    actionTile(
                        id: "overview.action.translate",
                        title: L10n.tr("menu.capture_translate", language: lang),
                        shortcut: captureTranslateShortcutDisplay,
                        symbol: "translate",
                        disabled: !coordinator.settings.enableTranslationModule
                    ) {
                        coordinator.triggerCapture(mode: .directTranslate)
                    }

                    actionTile(
                        id: "overview.action.clipboard",
                        title: L10n.tr("menu.clipboard_ocr", language: lang),
                        shortcut: coordinator.settings.shortcuts[.clipboardOCR]?.displayString ?? "",
                        symbol: "doc.on.clipboard",
                        disabled: !coordinator.settings.enableOCRModule
                    ) {
                        coordinator.triggerClipboardOCR()
                    }
                }

                // Modules
                surfaceCard {
                    VStack(spacing: 0) {
                        moduleRow(
                            title: L10n.tr("module.rightclick", language: lang),
                            symbol: "cursorarrow.click.2",
                            route: .rightClick,
                            isOn: Binding(
                                get: { coordinator.settings.enableRightClickModule },
                                set: { val in coordinator.updateSettings { $0.enableRightClickModule = val } }
                            )
                        )
                        Divider().padding(.leading, 36)
                        moduleRow(
                            title: L10n.tr("module.ocr", language: lang),
                            symbol: "text.viewfinder",
                            route: .ocr,
                            isOn: Binding(
                                get: { coordinator.settings.enableOCRModule },
                                set: { val in coordinator.updateSettings { $0.enableOCRModule = val } }
                            )
                        )
                        Divider().padding(.leading, 36)
                        moduleRow(
                            title: L10n.tr("module.translation", language: lang),
                            symbol: "translate",
                            route: .translation,
                            isOn: Binding(
                                get: { coordinator.settings.enableTranslationModule },
                                set: { val in coordinator.updateSettings { $0.enableTranslationModule = val } }
                            )
                        )
                    }
                }

                // Compact permission status row
                surfaceCard {
                    HStack(spacing: 10) {
                        Circle()
                            .fill(allReady ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(L10n.tr("perm.title", language: lang))
                            .font(.system(size: 13.5, weight: .medium))
                        Text(permissionSummary)
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.tr("common.open", language: lang)) {
                            router.selectedRoute = .permissions
                        }
                        .controlSize(.small)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                }

                // Recent items
                if !coordinator.history.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.tr("menu.recent_history", language: lang))
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.tr("nav.history", language: lang)) {
                                router.selectedRoute = .history
                            }
                            .buttonStyle(.link)
                            .font(.system(size: 12))
                        }

                        surfaceCard {
                            VStack(spacing: 0) {
                                let recent = Array(coordinator.history.prefix(4))
                                ForEach(Array(recent.enumerated()), id: \.element.id) { idx, rec in
                                    let isCopied = copiedRecentID == rec.id
                                    HStack(spacing: 10) {
                                        Image(systemName: rec.kind == .translation ? "translate" : (rec.kind == .qrCode ? "qrcode" : "text.viewfinder"))
                                            .font(.system(size: 12))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 18)
                                        Text((rec.resultText ?? rec.sourceText).replacingOccurrences(of: "\n", with: " "))
                                            .lineLimit(1)
                                            .font(.system(size: 13))
                                        Spacer(minLength: 8)
                                        Button {
                                            let pb = NSPasteboard.general
                                            pb.clearContents()
                                            pb.setString(rec.resultText ?? rec.sourceText, forType: .string)
                                            copiedRecentID = rec.id
                                            Task { @MainActor in
                                                try? await Task.sleep(for: .seconds(1.5))
                                                if copiedRecentID == rec.id { copiedRecentID = nil }
                                            }
                                        } label: {
                                            Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(isCopied ? .green : .secondary)
                                                .frame(width: 22, height: 22)
                                        }
                                        .buttonStyle(.borderless)
                                        .accessibilityLabel(L10n.tr(isCopied ? "common.copied" : "common.copy", language: lang))
                                        .help(L10n.tr(isCopied ? "common.copied" : "common.copy", language: lang))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)

                                    if idx < recent.count - 1 {
                                        Divider().padding(.leading, 42)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: 760, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .task {
            if !permissions.snapshot.hasCompletedInitialCheck {
                let pair = coordinator.preferredTranslationCheckPair
                await permissions.refreshAll(
                    force: false,
                    translationSource: pair.source,
                    translationTarget: pair.target
                )
            }
        }
    }

    @ViewBuilder
    private var updateStrip: some View {
        switch updater.state {
        case .idle, .checking, .upToDate:
            EmptyView()
        case .failed(let msg, let retryInfo):
            surfaceCard {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                    Text(L10n.tr("update.failed", language: lang, msg))
                        .font(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(L10n.tr("common.retry", language: lang)) {
                        if let retryInfo {
                            updater.installUpdateAndRestart(
                                retryInfo,
                                language: lang,
                                mirrorPrefix: coordinator.settings.updateMirrorPrefix
                            )
                        } else {
                            Task { await updater.checkForUpdates(userInitiated: true, language: lang) }
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        case .manualUpdateAvailable(let ver, let pageURL, let reason):
            surfaceCard {
                HStack(spacing: 10) {
                    Circle().fill(Color.orange).frame(width: 8, height: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.tr("update.manual_only_title", language: lang, ver.description))
                            .font(.system(size: 13, weight: .medium))
                        if !reason.isEmpty {
                            Text(reason)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer()
                    Link(L10n.tr("update.view_release", language: lang), destination: pageURL)
                        .font(.system(size: 12.5, weight: .medium))
                        .fixedSize()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        case .updateAvailable(let update),
             .downloading(let update, _, _, _),
             .verifying(let update),
             .installingAndRestarting(let update):
            surfaceCard {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        Circle().fill(Color.accentColor).frame(width: 8, height: 8)
                        Text(L10n.tr("update.available_title", language: lang, update.version.description))
                            .font(.system(size: 13.5, weight: .semibold))
                        Spacer()
                        switch updater.state {
                        case .updateAvailable:
                            Button(L10n.tr("update.install_restart", language: lang, update.version.description)) {
                                updater.installUpdateAndRestart(
                                    update,
                                    language: lang,
                                    mirrorPrefix: coordinator.settings.updateMirrorPrefix
                                )
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .fixedSize()
                        case .downloading:
                            Button(L10n.tr("update.cancel_download", language: lang)) {
                                updater.cancelOngoingUpdate()
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(!updater.state.isCancellable)
                        default:
                            EmptyView()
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
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
            }
        }
    }

    private var captureTranslateShortcutDisplay: String {
        if let doubleTap = coordinator.settings.translation.captureTranslateDoubleTapKey.shortSymbol {
            return doubleTap
        }
        return coordinator.settings.shortcuts[.captureTranslate]?.displayString ?? ""
    }

    private var needsOfflineLanguagePack: Bool {
        coordinator.settings.enableTranslationModule && coordinator.settings.translation.usesAppleOffline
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
        return "\(readyCount)/\(checks.count) \(L10n.tr("perm.status.granted", language: lang))"
    }

    private func surfaceCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
    }

    private func actionTile(
        id: String,
        title: String,
        shortcut: String,
        symbol: String,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(disabled ? .tertiary : .primary)
                    .frame(width: 22)
                Text(title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(disabled ? .secondary : .primary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if !shortcut.isEmpty {
                    Text(shortcut)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 13)
            .contentShape(Rectangle())
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .opacity(disabled ? 0.5 : 1.0)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .accessibilityIdentifier(id)
    }

    private func moduleRow(title: String, symbol: String, route: AppRoute, isOn: Binding<Bool>) -> some View {
        HStack(spacing: 10) {
            Button {
                router.selectedRoute = route
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isOn.wrappedValue ? .primary : .secondary)
                        .frame(width: 20)
                    Text(title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.primary)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(L10n.tr("common.open", language: lang))

            Toggle("", isOn: isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}
