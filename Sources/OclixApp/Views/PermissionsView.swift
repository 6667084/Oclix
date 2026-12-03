import AppKit
import OclixCore
import SwiftUI

public struct PermissionsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject private var permissions = PermissionManager.shared
    @State private var isPreparingPack = false
    @State private var isResettingTCC = false
    @State private var packFeedback: String?
    @State private var showingEnableFolderModePrompt = false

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
                translationPackRow

                if permissions.environment.isRunningFromAppBundle && hasAnyMissingTCCPermission {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "checkmark.seal")
                            .foregroundStyle(.secondary)
                        Text(L10n.tr("perm.tcc_persistence_note", language: lang))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 8)
                        Button {
                            guard !isResettingTCC else { return }
                            isResettingTCC = true
                            Task { @MainActor in
                                let outcome = await permissions.resetStaleTCCPermissions()
                                isResettingTCC = false
                                let msgKey = outcome.allCleared ? "perm.tcc_reset_done" : "perm.tcc_reset_partial"
                                coordinator.toastController.showMessage(
                                    L10n.tr(msgKey, language: lang),
                                    style: .info,
                                    duration: 4.5
                                )
                            }
                        } label: {
                            HStack(spacing: 4) {
                                if isResettingTCC {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(L10n.tr("perm.tcc_reset_stale", language: lang))
                            }
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(isResettingTCC)
                    }
                    .padding(.vertical, 2)
                }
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

            Section(L10n.tr("perm.disk_access_section", language: lang)) {
                diskAccessSectionContent
            }

            Section(L10n.tr("perm.env_title", language: lang)) {
                environmentRows
            }
        }
        .formStyle(.grouped)
        .alert(
            L10n.tr("perm.disk_mode.enable_prompt.title", language: lang),
            isPresented: $showingEnableFolderModePrompt
        ) {
            Button(L10n.tr("perm.disk_mode.enable_prompt.pick", language: lang)) {
                Task { @MainActor in
                    await Task.yield()
                    pickAuthorizedFolders()
                }
            }
            Button(L10n.tr("perm.disk_mode.enable_prompt.later", language: lang), role: .cancel) {}
        } message: {
            Text(L10n.tr("perm.disk_mode.enable_prompt.message", language: lang))
        }
        .task {
            await permissions.refreshAll(
                force: false,
                translationSource: checkPair.source,
                translationTarget: checkPair.target
            )
        }
    }

    private var hasAnyMissingTCCPermission: Bool {
        let s = permissions.snapshot
        guard s.hasCompletedInitialCheck else { return false }
        let missingFDA = (coordinator.settings.diskAccessMode == .fullDiskAccess) && !s.fullDiskAccessGranted
        return !s.screenRecordingGranted || !s.accessibilityGranted || missingFDA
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

    // MARK: - Disk Access Dual Mode (Full Disk Access vs Specific Authorized Folders)

    @ViewBuilder
    private var diskAccessSectionContent: some View {
        Picker(L10n.tr("perm.disk_mode.label", language: lang), selection: Binding(
            get: { coordinator.settings.diskAccessMode },
            set: { nextMode in
                guard nextMode != coordinator.settings.diskAccessMode else { return }
                coordinator.updateSettings { $0.diskAccessMode = nextMode }
                if nextMode == .specificFolders && coordinator.settings.authorizedFolders.isEmpty {
                    showingEnableFolderModePrompt = true
                }
            }
        )) {
            Text(L10n.tr("perm.disk_mode.full", language: lang)).tag(DiskAccessMode.fullDiskAccess)
            Text(L10n.tr("perm.disk_mode.folders", language: lang)).tag(DiskAccessMode.specificFolders)
        }
        .pickerStyle(.segmented)

        if coordinator.settings.diskAccessMode == .fullDiskAccess {
            let granted = permissions.snapshot.fullDiskAccessGranted
            let statusLabel: String = {
                if !permissions.snapshot.hasCompletedInitialCheck && permissions.isRefreshing {
                    return L10n.tr("perm.status.checking", language: lang)
                }
                return L10n.tr(granted ? "perm.status.granted" : "perm.status.optional", language: lang)
            }()
            let note: String? = granted ? nil : L10n.tr("perm.full_disk_access.desc", language: lang)

            permissionRow(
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
        } else {
            let folders = coordinator.settings.authorizedFolders
            let ready = !folders.isEmpty || permissions.snapshot.fullDiskAccessGranted
            let statusLabel = folders.isEmpty
                ? L10n.tr("perm.disk_mode.folders.empty", language: lang)
                : L10n.tr("perm.disk_mode.folders.count", language: lang, folders.count)

            permissionRow(
                title: L10n.tr("perm.disk_mode.folders", language: lang),
                statusText: statusLabel,
                ready: ready,
                note: nil
            ) {
                HStack(spacing: 8) {
                    Button(L10n.tr("perm.disk_mode.add_folder", language: lang)) {
                        pickAuthorizedFolders()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .fixedSize()

                    Button(L10n.tr("perm.disk_mode.open_files_folders", language: lang)) {
                        permissions.openFilesAndFoldersSettings()
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }

            Text(L10n.tr("perm.disk_mode.folders.desc", language: lang))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !folders.isEmpty {
                ForEach(folders) { entry in
                    HStack(spacing: 10) {
                        Image(systemName: "folder.badge.checkmark")
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(entry.displayName)
                                .font(.system(size: 13, weight: .medium))
                            Text(entry.path)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer(minLength: 6)
                        Button(role: .destructive) {
                            coordinator.updateSettings { s in
                                s.authorizedFolders.removeAll { $0.id == entry.id }
                            }
                        } label: {
                            Image(systemName: "trash")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.tr("common.delete", language: lang))
                        .help(L10n.tr("common.delete", language: lang))
                    }
                }
            }
        }
    }

    private func pickAuthorizedFolders() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.canCreateDirectories = false
        panel.prompt = L10n.tr("perm.disk_mode.panel_prompt", language: lang)
        panel.message = L10n.tr("perm.disk_mode.panel_message", language: lang)
        guard panel.runModal() == .OK else { return }

        let pickedURLs = panel.urls
        guard !pickedURLs.isEmpty else { return }

        var newEntries: [AuthorizedFolderEntry] = []
        for url in pickedURLs {
            let bookmark = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            newEntries.append(AuthorizedFolderEntry(
                path: url.standardizedFileURL.path,
                displayName: url.lastPathComponent,
                bookmarkData: bookmark
            ))
        }
        coordinator.addAuthorizedFolders(newEntries)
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

        if env.isRunningFromAppBundle {
            LabeledContent(L10n.tr("perm.env_code_identity", language: lang)) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(env.hasStableCodeIdentity ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(L10n.tr(env.hasStableCodeIdentity ? "perm.env_identity_stable" : "perm.env_identity_cdhash", language: lang))
                        .font(.system(size: 12.5))
                        .foregroundStyle(env.hasStableCodeIdentity ? Color.secondary : Color.orange)
                }
            }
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
