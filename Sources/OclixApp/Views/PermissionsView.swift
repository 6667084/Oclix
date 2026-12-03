import AppKit
import OclixCore
import SwiftUI

public struct PermissionsView: View {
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
        Form {
            Section {
                permissionRow(
                    title: L10n.tr("perm.screen_recording", language: lang),
                    statusText: statusText(granted: permissions.snapshot.screenRecordingGranted),
                    ready: permissions.snapshot.screenRecordingGranted,
                    note: nil
                ) {
                    Button(L10n.tr("perm.open_settings", language: lang)) {
                        permissions.openScreenRecordingSettings()
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("\(L10n.tr("perm.screen_recording", language: lang)) \(L10n.tr("perm.open_settings", language: lang))")
                }

                permissionRow(
                    title: L10n.tr("perm.accessibility", language: lang),
                    statusText: statusText(granted: permissions.snapshot.accessibilityGranted),
                    ready: permissions.snapshot.accessibilityGranted,
                    note: nil
                ) {
                    Button(L10n.tr("perm.open_settings", language: lang)) {
                        permissions.openAccessibilitySettings()
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("\(L10n.tr("perm.accessibility", language: lang)) \(L10n.tr("perm.open_settings", language: lang))")
                }

                finderExtensionRow
                fullDiskAccessRow
                translationPackRow
            } header: {
                HStack {
                    Text(L10n.tr("perm.title", language: lang))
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
                        HStack(spacing: 4) {
                            if permissions.isRefreshing {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                            Text(L10n.tr("perm.refresh", language: lang))
                        }
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .disabled(permissions.isRefreshing)
                    .accessibilityIdentifier("permissions.refresh")
                }
            }

            Section(L10n.tr("perm.env_title", language: lang)) {
                environmentRows
            }
        }
        .formStyle(.grouped)
        .task {
            await permissions.refreshAll(
                force: false,
                translationSource: checkPair.source,
                translationTarget: checkPair.target
            )
        }
    }

    // MARK: - FinderSync Extension Row

    private var finderExtensionRow: some View {
        let extStatus = permissions.snapshot.finderExtensionStatus
        let isReady = permissions.snapshot.finderExtensionEnabled

        let statusLabel: String = {
            if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
                return L10n.tr("perm.status.checking", language: lang)
            }
            switch extStatus {
            case .enabled: return L10n.tr("perm.status.granted", language: lang)
            case .pathMismatch: return L10n.tr("perm.status.path_mismatch", language: lang)
            case .registeredDisabled, .notRegistered: return L10n.tr("perm.status.missing", language: lang)
            case .notBundled: return L10n.tr("perm.status.not_bundled", language: lang)
            }
        }()

        let note: String? = {
            if let err = permissions.lastFinderExtensionError, !err.isEmpty { return err }
            switch extStatus {
            case .pathMismatch(let activePath, _):
                return L10n.tr("perm.ext_path_mismatch", language: lang, activePath)
            case .registeredDisabled:
                return L10n.tr("perm.finder_ext.disabled_desc", language: lang)
            case .notBundled:
                return L10n.tr("perm.finder_ext.not_bundled_desc", language: lang)
            case .enabled, .notRegistered:
                return nil
            }
        }()

        let enableTitleKey: String = {
            if case .pathMismatch = extStatus { return "perm.fix_finder_ext" }
            return "perm.enable_finder_ext"
        }()

        return permissionRow(
            title: L10n.tr("perm.finder_ext", language: lang),
            statusText: statusLabel,
            ready: isReady,
            note: note
        ) {
            HStack(spacing: 8) {
                if extStatus != .notBundled && !isReady {
                    Button {
                        Task {
                            let res = await permissions.attemptEnableFinderExtension()
                            if res.succeeded {
                                coordinator.pingFinderSnapshotChanged()
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if permissions.isEnablingFinderExtension {
                                ProgressView().controlSize(.mini)
                            }
                            Text(L10n.tr(enableTitleKey, language: lang))
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(permissions.isEnablingFinderExtension)
                }

                Button(L10n.tr("perm.open_settings", language: lang)) {
                    permissions.openFinderExtensionSettings()
                }
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("\(L10n.tr("perm.finder_ext", language: lang)) \(L10n.tr("perm.open_settings", language: lang))")
            }
        }
    }

    // MARK: - Full Disk Access Row (Recommended for Finder Right-Click file operations)

    private var fullDiskAccessRow: some View {
        let granted = permissions.snapshot.fullDiskAccessGranted
        let statusLabel: String = {
            if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
                return L10n.tr("perm.status.checking", language: lang)
            }
            return L10n.tr(granted ? "perm.status.granted" : "perm.status.optional", language: lang)
        }()
        let note: String? = granted ? nil : L10n.tr("perm.full_disk_access.desc", language: lang)

        return permissionRow(
            title: L10n.tr("perm.full_disk_access", language: lang),
            statusText: statusLabel,
            ready: granted,
            note: note
        ) {
            Button(L10n.tr("perm.open_settings", language: lang)) {
                permissions.openFullDiskAccessSettings()
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityLabel("\(L10n.tr("perm.full_disk_access", language: lang)) \(L10n.tr("perm.open_settings", language: lang))")
        }
    }

    // MARK: - Translation Language Pack Row

    private var translationPackRow: some View {
        let packStatus = permissions.snapshot.zhEnTranslationStatus
        let usingOnlineOnly = !coordinator.settings.translation.usesAppleOffline
        let isReady = (packStatus == .installed) || usingOnlineOnly

        let statusLabel: String = {
            if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
                return L10n.tr("perm.status.checking", language: lang)
            }
            switch packStatus {
            case .installed: return L10n.tr("perm.status.granted", language: lang)
            case .downloadable:
                return L10n.tr(usingOnlineOnly ? "perm.status.optional" : "perm.status.downloadable", language: lang)
            case .unsupported:
                return L10n.tr("perm.status.unsupported", language: lang)
            }
        }()

        let title = "\(L10n.tr("perm.lang_pack_base", language: lang)) (\(checkPair.source) ↔ \(checkPair.target))"

        return permissionRow(
            title: title,
            statusText: statusLabel,
            ready: isReady,
            note: packFeedback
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
                                packFeedback = nil
                            case .unsupported:
                                packFeedback = L10n.tr("perm.status.unsupported", language: lang)
                            case .failed(let msg):
                                packFeedback = L10n.tr("trans.lang_pack_failed", language: lang, msg)
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isPreparingPack {
                                ProgressView().controlSize(.mini)
                            }
                            Text(L10n.tr("common.download", language: lang))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(isPreparingPack)
                }

                Button(L10n.tr("perm.open_settings", language: lang)) {
                    permissions.openTranslationLanguageSettings()
                }
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel("\(title) \(L10n.tr("perm.open_settings", language: lang))")
            }
        }
    }

    // MARK: - Environment Rows

    @ViewBuilder
    private var environmentRows: some View {
        let env = permissions.environment
        let ipcOK = coordinator.ipcStartupStatus.isStarted

        LabeledContent(L10n.tr("perm.env_macos", language: lang)) {
            Text(env.macOSVersionString)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }

        LabeledContent(L10n.tr("perm.env_arch", language: lang)) {
            Text(env.architectureDisplay)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(.secondary)
        }

        LabeledContent(L10n.tr("perm.env_install_path", language: lang)) {
            Text(env.appBundlePath)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }

        if env.isRunningFromAppBundle && !env.isInstalledInApplications {
            Label(L10n.tr("perm.env_move_to_apps", language: lang), systemImage: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(.orange)
        }

        LabeledContent(L10n.tr("perm.ipc_title", language: lang)) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    ipcStatusLabel(ipcOK: ipcOK)
                    ipcActionButtons(ipcOK: ipcOK)
                }
                VStack(alignment: .trailing, spacing: 6) {
                    ipcStatusLabel(ipcOK: ipcOK)
                    HStack(spacing: 6) {
                        ipcActionButtons(ipcOK: ipcOK)
                    }
                }
            }
        }

        if !env.registeredExtensionPaths.isEmpty {
            LabeledContent(L10n.tr("perm.env_registered_ext", language: lang)) {
                VStack(alignment: .trailing, spacing: 2) {
                    ForEach(env.registeredExtensionPaths, id: \.self) { path in
                        Text(path)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                    }
                }
            }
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

    private func statusText(granted: Bool) -> String {
        if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
            return L10n.tr("perm.status.checking", language: lang)
        }
        return L10n.tr(granted ? "perm.status.granted" : "perm.status.missing", language: lang)
    }

    private func ipcStatusLabel(ipcOK: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(ipcOK ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(ipcStatusDescription)
                .font(.system(size: 12.5))
                .foregroundStyle(ipcOK ? Color.secondary : Color.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func ipcActionButtons(ipcOK: Bool) -> some View {
        if !ipcOK {
            Button(L10n.tr("perm.ipc_retry", language: lang)) {
                coordinator.retryStartIPCServer()
            }
            .controlSize(.mini)
            .fixedSize()
        }
        if coordinator.isIPCDedupCorrupted {
            Button(L10n.tr("perm.ipc_reset_dedup", language: lang)) {
                coordinator.resetCorruptedIPCDedupStore()
            }
            .controlSize(.mini)
            .fixedSize()
        }
    }

    private func permissionRow<Actions: View>(
        title: String,
        statusText: String,
        ready: Bool,
        note: String?,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    rowTitle(title: title, statusText: statusText, ready: ready, singleLine: true)
                    Spacer(minLength: 10)
                    actions()
                }
                VStack(alignment: .leading, spacing: 8) {
                    rowTitle(title: title, statusText: statusText, ready: ready, singleLine: false)
                    HStack {
                        Spacer()
                        actions()
                    }
                }
            }

            if let note, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)
    }

    private func rowTitle(title: String, statusText: String, ready: Bool, singleLine: Bool) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(ready ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
            Text(title)
                .font(.system(size: 13.5, weight: .medium))
                .fixedSize(horizontal: singleLine, vertical: !singleLine)
            Text(statusText)
                .font(.caption)
                .foregroundStyle(ready ? Color.secondary : Color.orange)
                .fixedSize(horizontal: singleLine, vertical: false)
        }
    }
}
