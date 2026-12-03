import AppKit
import OclixCore
import SwiftUI

public struct BackupAndUpdateView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject private var updater = UpdateManager.shared
    @State private var confirmingResetDefaults = false
    @State private var mirrorPrefixDraft: String = ""

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        Form {
            if coordinator.hasUnrecoveredCorruptedSettings {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L10n.tr("backup.corrupted_banner", language: lang), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                        HStack(spacing: 8) {
                            if let url = coordinator.corruptedConfigBackupURL {
                                Button(L10n.tr("history.reveal_backup", language: lang)) {
                                    NSWorkspace.shared.activateFileViewerSelecting([url])
                                }
                                .controlSize(.small)
                            }
                            Button(L10n.tr("backup.import", language: lang)) {
                                _ = coordinator.importSettingsBackup()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            Button(L10n.tr("backup.reset", language: lang), role: .destructive) {
                                confirmingResetDefaults = true
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            if let warn = coordinator.legacyMigrationWarning {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(L10n.tr("backup.legacy_key_warning", language: lang, warn), systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                        Button(L10n.tr("backup.legacy_ack_button", language: lang)) {
                            coordinator.acknowledgeLegacyMigrationWarning()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 2)
                }
            }

            Section(L10n.tr("update.section_title", language: lang)) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .center) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Oclix v\(OclixVersion.current)")
                                .font(.system(size: 13.5, weight: .semibold))
                            HStack(spacing: 6) {
                                Text(OclixVersion.currentArchitectureDisplayName)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                if let lastCheck = updater.lastCheckedAt {
                                    Text("· \(L10n.tr("update.last_checked", language: lang, lastCheck.formatted(date: .abbreviated, time: .shortened)))")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        Spacer()
                        Button {
                            Task { await updater.checkForUpdates(userInitiated: true, language: lang) }
                        } label: {
                            Label(L10n.tr("update.check_now", language: lang), systemImage: "arrow.triangle.2.circlepath")
                        }
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(updater.state.isBusy)
                        .accessibilityIdentifier("update.check_now")
                    }

                    updateStatusView

                    Divider()

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(L10n.tr("update.mirror_prefix", language: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.tr("update.mirror_reset", language: lang)) {
                                mirrorPrefixDraft = "https://gh-proxy.com/"
                                coordinator.updateSettings { $0.updateMirrorPrefix = "https://gh-proxy.com/" }
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }
                        HStack(spacing: 8) {
                            TextField("https://gh-proxy.com/", text: $mirrorPrefixDraft)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12, design: .monospaced))
                                .onSubmit { commitMirrorPrefix() }
                            Button(L10n.tr("common.ok", language: lang)) {
                                commitMirrorPrefix()
                            }
                            .controlSize(.small)
                        }
                        Text(L10n.tr("update.mirror_hint", language: lang))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
                .onAppear {
                    mirrorPrefixDraft = coordinator.settings.updateMirrorPrefix
                }
                .onDisappear {
                    let draft = mirrorPrefixDraft
                    let coord = coordinator
                    Task { @MainActor in
                        Self.commitMirrorPrefixValue(draft, coordinator: coord)
                    }
                }
            }

            Section(L10n.tr("settings.section.backup", language: lang)) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        backupButtons
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            exportButton
                            importButton
                        }
                        resetButton
                    }
                }
            }

            Section(L10n.tr("settings.section.about", language: lang)) {
                LabeledContent(L10n.tr("about.version_label", language: lang), value: "v\(OclixVersion.current)")
                LabeledContent(L10n.tr("about.license_label", language: lang), value: L10n.tr("about.license", language: lang))
                LabeledContent("GitHub") {
                    Link(L10n.tr("about.repo", language: lang), destination: URL(string: "https://github.com/6667084/Oclix")!)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(
            L10n.tr("backup.reset_confirm.title", language: lang),
            isPresented: $confirmingResetDefaults,
            titleVisibility: .visible
        ) {
            Button(L10n.tr("backup.reset", language: lang), role: .destructive) {
                coordinator.resetFactoryDefaults()
            }
            Button(L10n.tr("common.cancel", language: lang), role: .cancel) {}
        } message: {
            Text(L10n.tr("backup.reset_confirm.message", language: lang))
        }
    }

    @ViewBuilder
    private var backupButtons: some View {
        exportButton
        importButton
        Spacer()
        resetButton
    }

    private var exportButton: some View {
        Button(L10n.tr("backup.export", language: lang)) {
            coordinator.exportSettingsBackup()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
    }

    private var importButton: some View {
        Button(L10n.tr("backup.import", language: lang)) {
            _ = coordinator.importSettingsBackup()
        }
        .controlSize(.small)
        .fixedSize()
    }

    private var resetButton: some View {
        Button(L10n.tr("backup.reset", language: lang), role: .destructive) {
            confirmingResetDefaults = true
        }
        .controlSize(.small)
        .fixedSize()
    }

    @ViewBuilder
    private var updateStatusView: some View {
        switch updater.state {
        case .idle:
            EmptyView()

        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(L10n.tr("update.checking", language: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .upToDate(let ver, _):
            HStack(spacing: 6) {
                Circle().fill(Color.green).frame(width: 7, height: 7)
                Text(L10n.tr("update.up_to_date", language: lang, ver))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        case .updateAvailable(let info):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                    Text(L10n.tr("update.available_title", language: lang, info.version.description))
                        .font(.system(size: 13, weight: .semibold))
                    Spacer()
                    Link(L10n.tr("update.view_release", language: lang), destination: info.releasePageURL)
                        .font(.caption)
                }

                if !info.releaseNotes.isEmpty {
                    DisclosureGroup(L10n.tr("update.release_notes", language: lang)) {
                        ScrollView {
                            Text(info.releaseNotes)
                                .font(.system(size: 11.5, design: .monospaced))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .textSelection(.enabled)
                        }
                        .frame(maxHeight: 110)
                    }
                    .font(.caption)
                }

                Button {
                    updater.installUpdateAndRestart(
                        info,
                        language: lang,
                        mirrorPrefix: coordinator.settings.updateMirrorPrefix
                    )
                } label: {
                    Label(
                        L10n.tr("update.install_restart", language: lang, info.version.description),
                        systemImage: "arrow.down.circle.fill"
                    )
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(10)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))

        case .manualUpdateAvailable(let version, let pageURL, let reason):
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("update.manual_only_title", language: lang, version.description))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                Text(L10n.tr("update.manual_only_desc", language: lang, reason))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Link(L10n.tr("update.view_release", language: lang), destination: pageURL)
                    .font(.caption.weight(.medium))
            }
            .padding(10)
            .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

        case .downloading(let info, let progress, let received, let total):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress)
                HStack {
                    Text(L10n.tr("update.downloading", language: lang, info.dmgAssetName, Int((progress * 100).rounded())))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(formatMB(received)) / \(formatMB(total))")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button(L10n.tr("update.cancel_download", language: lang)) {
                        updater.cancelOngoingUpdate()
                    }
                    .controlSize(.small)
                    .disabled(!updater.state.isCancellable)
                }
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

        case .failed(let msg, let retryInfo):
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Label(L10n.tr("update.failed", language: lang, msg), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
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
                }
                if let retryInfo {
                    HStack(spacing: 12) {
                        Link(
                            L10n.tr("update.download_via_mirror", language: lang),
                            destination: updater.preferredManualDownloadURL(
                                for: retryInfo,
                                mirrorPrefix: coordinator.settings.updateMirrorPrefix
                            )
                        )
                        .font(.caption.weight(.medium))

                        Link(
                            L10n.tr("update.view_release", language: lang),
                            destination: retryInfo.releasePageURL
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func commitMirrorPrefix() {
        let normalized = Self.commitMirrorPrefixValue(mirrorPrefixDraft, coordinator: coordinator)
        if let normalized {
            mirrorPrefixDraft = normalized
        } else {
            mirrorPrefixDraft = coordinator.settings.updateMirrorPrefix
        }
    }

    @MainActor
    @discardableResult
    private static func commitMirrorPrefixValue(_ rawDraft: String, coordinator: AppCoordinator) -> String? {
        let trimmed = rawDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized: String
        if trimmed.isEmpty {
            normalized = ""
        } else if let valid = UpdateTrustPolicy.normalizedMirrorPrefix(trimmed) {
            normalized = valid
        } else {
            return nil
        }
        if coordinator.settings.updateMirrorPrefix != normalized {
            coordinator.updateSettings { $0.updateMirrorPrefix = normalized }
        }
        return normalized
    }

    private func formatMB(_ bytes: Int64) -> String {
        let mb = Double(max(0, bytes)) / 1_048_576.0
        return String(format: "%.1f MB", mb)
    }
}
