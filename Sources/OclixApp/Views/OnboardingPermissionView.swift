import AppKit
import OclixCore
import SwiftUI

public struct OnboardingPermissionView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject private var permissions = PermissionManager.shared
    @State private var isPreparingPack = false
    @State private var packFeedback: String?

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    private var checkPair: (source: String, target: String) {
        coordinator.preferredTranslationCheckPair
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("perm.title", language: lang))
                            .font(.title2.bold())
                        Text(L10n.tr("perm.subtitle", language: lang))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task {
                            await permissions.refreshAll(
                                force: true,
                                translationSource: checkPair.source,
                                translationTarget: checkPair.target
                            )
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if permissions.isRefreshing {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(L10n.tr("perm.refresh", language: lang))
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(permissions.isRefreshing)
                }

                // 0. Live System & Runtime Environment Diagnostics Card
                environmentDiagnosticsCard

                // 1. Screen Recording
                permissionCard(
                    title: L10n.tr("perm.screen_recording", language: lang),
                    desc: L10n.tr("perm.screen_recording.desc", language: lang),
                    symbol: "rectangle.dashed.badge.record",
                    granted: permissions.snapshot.screenRecordingGranted,
                    statusLabel: statusText(granted: permissions.snapshot.screenRecordingGranted)
                ) {
                    Button(L10n.tr("perm.open_settings", language: lang)) {
                        permissions.openScreenRecordingSettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                }

                // 2. Accessibility
                permissionCard(
                    title: L10n.tr("perm.accessibility", language: lang),
                    desc: L10n.tr("perm.accessibility.desc", language: lang),
                    symbol: "figure.walk.circle",
                    granted: permissions.snapshot.accessibilityGranted,
                    statusLabel: statusText(granted: permissions.snapshot.accessibilityGranted)
                ) {
                    Button(L10n.tr("perm.open_settings", language: lang)) {
                        permissions.openAccessibilitySettings()
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                }

                // 3. FinderSync Extension (full path-mismatch & sandbox diagnostics)
                finderExtensionCard

                // 4. macOS 15 Translation Language Pack
                translationPackCard
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .task {
            await permissions.refreshAll(
                force: false,
                translationSource: checkPair.source,
                translationTarget: checkPair.target
            )
        }
    }

    // MARK: - System Environment & IPC Service Diagnostics

    private var environmentDiagnosticsCard: some View {
        let env = permissions.environment
        let ipcOK = coordinator.ipcStartupStatus.isStarted

        return GroupBox {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "desktopcomputer")
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.tr("perm.env_title", language: lang))
                        .font(.headline)
                    Spacer()
                    Text("Oclix v\(env.appVersion)")
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                }

                Divider()

                Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 14, verticalSpacing: 6) {
                    GridRow {
                        Text(L10n.tr("perm.env_macos", language: lang))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(env.macOSVersionString)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                    }
                    GridRow {
                        Text(L10n.tr("perm.env_arch", language: lang))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(env.architectureDisplay)
                            .font(.caption.monospaced())
                    }
                    GridRow {
                        Text(L10n.tr("perm.env_install_path", language: lang))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(env.appBundlePath)
                                .font(.caption.monospaced())
                                .lineLimit(2)
                                .textSelection(.enabled)
                            if env.isRunningFromAppBundle && !env.isInstalledInApplications {
                                Label(L10n.tr("perm.env_move_to_apps", language: lang), systemImage: "exclamationmark.triangle.fill")
                                    .font(.caption2)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                    GridRow {
                        Text(L10n.tr("perm.ipc_title", language: lang))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            Image(systemName: ipcOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(ipcOK ? .green : .orange)
                                .font(.caption)
                            Text(ipcStatusDescription)
                                .font(.caption)
                                .foregroundStyle(ipcOK ? Color.primary : Color.orange)
                            if !ipcOK {
                                Button(L10n.tr("perm.ipc_retry", language: lang)) {
                                    coordinator.retryStartIPCServer()
                                }
                                .controlSize(.mini)
                            }
                            if coordinator.isIPCDedupCorrupted {
                                Button(L10n.tr("perm.ipc_reset_dedup", language: lang)) {
                                    coordinator.resetCorruptedIPCDedupStore()
                                }
                                .controlSize(.mini)
                            }
                        }
                    }
                    if !env.registeredExtensionPaths.isEmpty {
                        GridRow {
                            Text(L10n.tr("perm.env_registered_ext", language: lang))
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                ForEach(env.registeredExtensionPaths, id: \.self) { path in
                                    Text(path)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private var ipcStatusDescription: String {
        switch coordinator.ipcStartupStatus {
        case .started:
            return L10n.tr("perm.ipc_running", language: lang)
        case .socketPathTooLong(_, let bytes, let maxBytes):
            return L10n.tr("rc.ipc_path_too_long", language: lang, bytes, maxBytes)
        case .bindFailed(let msg):
            return L10n.tr("perm.ipc_failed", language: lang, msg)
        }
    }

    // MARK: - FinderSync Extension Card

    private var finderExtensionCard: some View {
        let extStatus = permissions.snapshot.finderExtensionStatus
        let isReady = permissions.snapshot.finderExtensionEnabled
        let statusBadge: String = {
            if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
                return L10n.tr("perm.status.checking", language: lang)
            }
            switch extStatus {
            case .enabled:
                return L10n.tr("perm.status.granted", language: lang)
            case .pathMismatch:
                return L10n.tr("perm.status.path_mismatch", language: lang)
            case .registeredDisabled, .notRegistered:
                return L10n.tr("perm.status.missing", language: lang)
            case .notBundled:
                return L10n.tr("perm.status.not_bundled", language: lang)
            }
        }()

        let detailText: String = {
            if let err = permissions.lastFinderExtensionError, !err.isEmpty {
                return err
            }
            switch extStatus {
            case .enabled:
                return L10n.tr("perm.finder_ext.desc", language: lang)
            case .pathMismatch(let activePath, _):
                return L10n.tr("perm.ext_path_mismatch", language: lang, activePath)
            case .registeredDisabled:
                return L10n.tr("perm.finder_ext.disabled_desc", language: lang)
            case .notRegistered:
                return L10n.tr("perm.finder_ext.desc", language: lang)
            case .notBundled:
                return L10n.tr("perm.finder_ext.not_bundled_desc", language: lang)
            }
        }()

        let enableTitleKey: String = {
            if case .pathMismatch = extStatus {
                return "perm.fix_finder_ext"
            }
            return "perm.enable_finder_ext"
        }()

        return permissionCard(
            title: L10n.tr("perm.finder_ext", language: lang),
            desc: detailText,
            symbol: "cursorarrow.click.2",
            granted: isReady,
            statusLabel: statusBadge
        ) {
            HStack(spacing: 8) {
                Button {
                    Task {
                        let res = await permissions.attemptEnableFinderExtension()
                        if res.succeeded {
                            coordinator.pingFinderSnapshotChanged()
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if permissions.isEnablingFinderExtension {
                            ProgressView().controlSize(.small)
                        }
                        Text(L10n.tr(enableTitleKey, language: lang))
                    }
                }
                .buttonStyle(.bordered)
                .fixedSize()
                .disabled(permissions.isEnablingFinderExtension || extStatus == .notBundled)

                Button(L10n.tr("perm.open_settings", language: lang)) {
                    permissions.openFinderExtensionSettings()
                }
                .buttonStyle(.borderedProminent)
                .fixedSize()
            }
        }
    }

    // MARK: - Translation Language Pack Card

    private var translationPackCard: some View {
        let packStatus = permissions.snapshot.zhEnTranslationStatus
        let usingOnline = coordinator.settings.translation.engine != .appleOffline
        let packInstalled = packStatus == .installed
        let packStatusLabel: String = {
            if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
                return L10n.tr("perm.status.checking", language: lang)
            }
            switch packStatus {
            case .installed: return L10n.tr("perm.status.granted", language: lang)
            case .downloadable:
                return L10n.tr(usingOnline ? "perm.status.optional" : "perm.status.downloadable", language: lang)
            case .unsupported:
                return L10n.tr("perm.status.unsupported", language: lang)
            }
        }()

        let pairTitle = "\(checkPair.source) ↔ \(checkPair.target)"
        let descText: String = {
            if let fb = packFeedback { return fb }
            if usingOnline {
                return L10n.tr("perm.lang_pack.online_optional", language: lang)
            }
            return L10n.tr("perm.lang_pack.desc", language: lang)
        }()

        return permissionCard(
            title: "\(L10n.tr("perm.lang_pack_base", language: lang)) (\(pairTitle))",
            desc: descText,
            symbol: "globe.badge.chevron.backward",
            granted: packInstalled || usingOnline,
            statusLabel: packStatusLabel
        ) {
            HStack(spacing: 8) {
                if packStatus == .downloadable {
                    Button {
                        isPreparingPack = true
                        packFeedback = L10n.tr("trans.lang_pack_downloading", language: lang)
                        Task {
                            let outcome = await AppleTranslationBridge.shared.prepareLanguagePack(
                                sourceCode: checkPair.source,
                                targetCode: checkPair.target
                            )
                            await permissions.refreshAll(
                                force: true,
                                translationSource: checkPair.source,
                                translationTarget: checkPair.target
                            )
                            isPreparingPack = false
                            switch outcome {
                            case .ready:
                                TranslationCoordinator.shared.clearCache()
                                packFeedback = L10n.tr("trans.lang_pack_ready", language: lang)
                            case .unsupported:
                                packFeedback = L10n.tr("perm.status.unsupported", language: lang)
                            case .failed(let msg):
                                packFeedback = L10n.tr("trans.lang_pack_failed", language: lang, msg)
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isPreparingPack {
                                ProgressView().controlSize(.small)
                            }
                            Text(L10n.tr("trans.popup.download_lang_pack", language: lang))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .fixedSize()
                    .disabled(isPreparingPack)
                }

                Button(L10n.tr("perm.open_settings", language: lang)) {
                    permissions.openTranslationLanguageSettings()
                }
                .buttonStyle(.bordered)
                .fixedSize()
            }
        }
    }

    private func statusText(granted: Bool) -> String {
        if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
            return L10n.tr("perm.status.checking", language: lang)
        }
        return L10n.tr(granted ? "perm.status.granted" : "perm.status.missing", language: lang)
    }

    private func permissionCard<Actions: View>(
        title: String,
        desc: String,
        symbol: String,
        granted: Bool,
        statusLabel: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        let infoBlock = HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 24))
                .foregroundStyle(granted ? .green : .orange)
                .frame(width: 38)

            VStack(alignment: .leading, spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.headline)
                            .fixedSize(horizontal: true, vertical: false)
                        statusPill(statusLabel, granted: granted)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.headline)
                            .fixedSize(horizontal: false, vertical: true)
                        statusPill(statusLabel, granted: granted)
                    }
                }
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        return GroupBox {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 14) {
                    infoBlock
                    Spacer(minLength: 10)
                    actions()
                }
                .padding(8)

                VStack(alignment: .leading, spacing: 10) {
                    infoBlock
                    HStack {
                        Spacer()
                        actions()
                    }
                }
                .padding(8)
            }
        }
    }

    private func statusPill(_ label: String, granted: Bool) -> some View {
        Text(label)
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background((granted ? Color.green : Color.orange).opacity(0.15), in: Capsule())
            .foregroundStyle(granted ? .green : .orange)
            .lineLimit(1)
    }
}
