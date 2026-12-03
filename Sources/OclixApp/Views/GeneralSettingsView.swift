import AppKit
import OclixCore
import SwiftUI

public struct GeneralSettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject private var permissions = PermissionManager.shared
    @State private var launchLoginNotice: String?

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        Form {
            Section(L10n.tr("settings.section.appearance", language: lang)) {
                Picker(L10n.tr("general.language", language: lang), selection: Binding(
                    get: { coordinator.settings.language },
                    set: { val in coordinator.updateSettings { $0.language = val } }
                )) {
                    Text(L10n.tr("general.language.system", language: lang)).tag(AppLanguage.system)
                    Text(L10n.tr("general.language.zh", language: lang)).tag(AppLanguage.zhHans)
                    Text(L10n.tr("general.language.en", language: lang)).tag(AppLanguage.en)
                }

                Picker(L10n.tr("general.appearance", language: lang), selection: Binding(
                    get: { coordinator.settings.appearance },
                    set: { val in coordinator.updateSettings { $0.appearance = val } }
                )) {
                    Text(L10n.tr("general.appearance.system", language: lang)).tag(AppAppearance.system)
                    Text(L10n.tr("general.appearance.light", language: lang)).tag(AppAppearance.light)
                    Text(L10n.tr("general.appearance.dark", language: lang)).tag(AppAppearance.dark)
                }

                Toggle(L10n.tr("general.dock", language: lang), isOn: Binding(
                    get: { coordinator.settings.showDockIcon },
                    set: { val in coordinator.updateSettings { $0.showDockIcon = val } }
                ))

                VStack(alignment: .leading, spacing: 6) {
                    Toggle(L10n.tr("general.launch_at_login", language: lang), isOn: Binding(
                        get: { permissions.launchAtLoginState == .enabled },
                        set: { val in
                            switch LaunchAtLoginManager.setEnabled(val) {
                            case .success(let actualState):
                                permissions.launchAtLoginState = actualState
                                coordinator.updateSettings { $0.launchAtLogin = (actualState == .enabled) }
                                launchLoginNotice = (actualState == .requiresApproval)
                                    ? L10n.tr("general.launch_at_login.pending", language: lang)
                                    : nil
                            case .failure(let err):
                                permissions.launchAtLoginState = LaunchAtLoginManager.status
                                coordinator.updateSettings { $0.launchAtLogin = (permissions.launchAtLoginState == .enabled) }
                                launchLoginNotice = L10n.tr("general.launch_at_login.failed", language: lang, err.localizedDescription)
                            }
                        }
                    ))

                    if permissions.launchAtLoginState == .requiresApproval {
                        HStack(spacing: 8) {
                            Text(L10n.tr("general.launch_at_login.pending", language: lang))
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Spacer()
                            Button(L10n.tr("perm.open_settings", language: lang)) {
                                LaunchAtLoginManager.openLoginItemsSettings()
                            }
                            .controlSize(.small)
                        }
                    } else if let notice = launchLoginNotice {
                        Text(notice)
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }

                Toggle(L10n.tr("general.auto_update", language: lang), isOn: Binding(
                    get: { coordinator.settings.autoCheckUpdates },
                    set: { val in coordinator.updateSettings { $0.autoCheckUpdates = val } }
                ))
            }

            Section(L10n.tr("nav.history", language: lang)) {
                Toggle(L10n.tr("general.history_enabled", language: lang), isOn: Binding(
                    get: { coordinator.settings.saveHistory },
                    set: { val in coordinator.updateSettings { $0.saveHistory = val } }
                ))

                Picker(L10n.tr("general.history_retention", language: lang), selection: Binding(
                    get: { coordinator.settings.historyRetentionDays },
                    set: { val in coordinator.updateSettings { $0.historyRetentionDays = val } }
                )) {
                    Text(L10n.tr("general.history_retention.days", language: lang, 7)).tag(7)
                    Text(L10n.tr("general.history_retention.days", language: lang, 30)).tag(30)
                    Text(L10n.tr("general.history_retention.days", language: lang, 90)).tag(90)
                    Text(L10n.tr("general.history_retention.forever", language: lang)).tag(0)
                }
                .disabled(!coordinator.settings.saveHistory)
            }

            Section(L10n.tr("settings.section.automation", language: lang)) {
                Toggle(L10n.tr("general.external_automation", language: lang), isOn: Binding(
                    get: { coordinator.settings.allowExternalSensitiveURLActions },
                    set: { val in coordinator.updateSettings { $0.allowExternalSensitiveURLActions = val } }
                ))
            }
        }
        .formStyle(.grouped)
    }
}
