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

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("perm.title", language: lang))
                            .font(.title2.bold())
                        Text(L10n.tr("perm.subtitle", language: lang))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button {
                        Task { await permissions.refreshAll() }
                    } label: {
                        Label(L10n.tr("perm.refresh", language: lang), systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                }

                // 1. Screen Recording
                permissionCard(
                    title: L10n.tr("perm.screen_recording", language: lang),
                    desc: L10n.tr("perm.screen_recording.desc", language: lang),
                    symbol: "rectangle.dashed.badge.record",
                    granted: permissions.snapshot.screenRecordingGranted,
                    statusLabel: L10n.tr(permissions.snapshot.screenRecordingGranted ? "perm.status.granted" : "perm.status.missing", language: lang)
                ) {
                    Button(L10n.tr("perm.open_settings", language: lang)) {
                        permissions.openScreenRecordingSettings()
                    }
                    .buttonStyle(.borderedProminent)
                }

                // 2. Accessibility
                permissionCard(
                    title: L10n.tr("perm.accessibility", language: lang),
                    desc: L10n.tr("perm.accessibility.desc", language: lang),
                    symbol: "figure.walk.circle",
                    granted: permissions.snapshot.accessibilityGranted,
                    statusLabel: L10n.tr(permissions.snapshot.accessibilityGranted ? "perm.status.granted" : "perm.status.missing", language: lang)
                ) {
                    Button(L10n.tr("perm.open_settings", language: lang)) {
                        permissions.openAccessibilitySettings()
                    }
                    .buttonStyle(.borderedProminent)
                }

                // 3. FinderSync Extension
                permissionCard(
                    title: L10n.tr("perm.finder_ext", language: lang),
                    desc: permissions.lastFinderExtensionError ?? L10n.tr("perm.finder_ext.desc", language: lang),
                    symbol: "cursorarrow.click.2",
                    granted: permissions.snapshot.finderExtensionEnabled,
                    statusLabel: L10n.tr(permissions.snapshot.finderExtensionEnabled ? "perm.status.granted" : "perm.status.missing", language: lang)
                ) {
                    HStack(spacing: 8) {
                        Button(L10n.tr("perm.enable_finder_ext", language: lang)) {
                            Task { _ = await permissions.attemptEnableFinderExtension() }
                        }
                        .buttonStyle(.bordered)

                        Button(L10n.tr("perm.open_settings", language: lang)) {
                            permissions.openFinderExtensionSettings()
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                // 4. macOS 15 Translation Language Pack (accurately distinguishes installed / downloadable / unsupported)
                let packStatus = permissions.snapshot.zhEnTranslationStatus
                let packInstalled = packStatus == .installed
                let packStatusKey: String = {
                    switch packStatus {
                    case .installed: return "perm.status.granted"
                    case .downloadable: return "perm.status.downloadable"
                    case .unsupported: return "perm.status.unsupported"
                    }
                }()
                permissionCard(
                    title: L10n.tr("perm.lang_pack", language: lang),
                    desc: packFeedback ?? L10n.tr("perm.lang_pack.desc", language: lang),
                    symbol: "globe.badge.chevron.backward",
                    granted: packInstalled,
                    statusLabel: L10n.tr(packStatusKey, language: lang)
                ) {
                    HStack(spacing: 8) {
                        if packStatus == .downloadable {
                            Button(L10n.tr("trans.popup.download_lang_pack", language: lang)) {
                                isPreparingPack = true
                                packFeedback = L10n.tr("trans.lang_pack_downloading", language: lang)
                                Task {
                                    let outcome = await AppleTranslationBridge.shared.prepareLanguagePack(
                                        sourceCode: "en",
                                        targetCode: "zh-Hans"
                                    )
                                    await permissions.refreshAll()
                                    isPreparingPack = false
                                    switch outcome {
                                    case .ready:
                                        packFeedback = L10n.tr("trans.lang_pack_ready", language: lang)
                                    case .unsupported:
                                        packFeedback = L10n.tr("perm.status.unsupported", language: lang)
                                    case .failed(let msg):
                                        packFeedback = L10n.tr("trans.lang_pack_failed", language: lang, msg)
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isPreparingPack)
                        }

                        Button(L10n.tr("perm.open_settings", language: lang)) {
                            permissions.openTranslationLanguageSettings()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
            .padding(24)
        }
        .task {
            await permissions.refreshAll()
        }
    }

    private func permissionCard<Actions: View>(
        title: String,
        desc: String,
        symbol: String,
        granted: Bool,
        statusLabel: String,
        @ViewBuilder actions: () -> Actions
    ) -> some View {
        GroupBox {
            HStack(alignment: .center, spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 24))
                    .foregroundStyle(granted ? .green : .orange)
                    .frame(width: 40)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(title).font(.headline)
                        Text(statusLabel)
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background((granted ? Color.green : Color.orange).opacity(0.15), in: Capsule())
                            .foregroundStyle(granted ? .green : .orange)
                    }
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
                actions()
            }
            .padding(8)
        }
    }
}
