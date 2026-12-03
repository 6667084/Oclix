import AppKit
import OclixCore
import SwiftUI

public struct GeneralSettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject public var router: WindowRouter
    @ObservedObject private var permissions = PermissionManager.shared
    @State private var launchLoginNotice: String?
    @State private var proxyURLDraft: String = ""
    @State private var proxyTestTask: Task<Void, Never>? = nil
    @State private var isTestingProxy: Bool = false
    @State private var proxyTestNotice: String? = nil
    @State private var proxyTestIsError: Bool = false
    @State private var closeHandlerToken: UUID? = nil

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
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

            // Global Network Proxy (shared by Online Translation & One-Click GitHub Auto-Updates)
            Section(L10n.tr("trans.proxy_section", language: lang)) {
                proxyConfigRows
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
        .onAppear {
            proxyURLDraft = coordinator.settings.networkProxy.customProxyURL
            proxyTestNotice = nil
            closeHandlerToken = router.registerCloseHandler { [weak coordinator] in
                guard let coordinator, coordinator.settings.networkProxy.mode == .custom else { return }
                Self.commitProxyValue(proxyURLDraft, coordinator: coordinator)
            }
        }
        .onChange(of: coordinator.settings.networkProxy.customProxyURL) { _, updated in
            if updated != proxyURLDraft {
                proxyURLDraft = updated
            }
        }
        .onDisappear {
            proxyTestTask?.cancel()
            proxyTestTask = nil
            isTestingProxy = false
            router.unregisterCloseHandler(closeHandlerToken)
            closeHandlerToken = nil
            let draft = proxyURLDraft
            let coord = coordinator
            let shouldCommit = (coordinator.settings.networkProxy.mode == .custom)
            if shouldCommit {
                Task { @MainActor in
                    Self.commitProxyValue(draft, coordinator: coord)
                }
            }
        }
    }

    // MARK: - Global Network Proxy Rows

    @ViewBuilder
    private var proxyConfigRows: some View {
        Picker(L10n.tr("trans.proxy.mode", language: lang), selection: Binding(
            get: { coordinator.settings.networkProxy.mode },
            set: { mode in
                proxyTestTask?.cancel()
                isTestingProxy = false
                proxyTestNotice = nil
                coordinator.updateSettings { $0.networkProxy.mode = mode }
            }
        )) {
            Text(L10n.tr("trans.proxy.system", language: lang)).tag(TranslationProxyMode.system)
            Text(L10n.tr("trans.proxy.direct", language: lang)).tag(TranslationProxyMode.direct)
            Text(L10n.tr("trans.proxy.custom", language: lang)).tag(TranslationProxyMode.custom)
        }

        Text(L10n.tr("general.proxy.scope_hint", language: lang))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

        if coordinator.settings.networkProxy.mode == .custom {
            let trimmedProxy = proxyURLDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            let isProxyValid = TranslationProxyEndpoint.parse(trimmedProxy) != nil

            TextField(
                L10n.tr("trans.proxy.address", language: lang),
                text: $proxyURLDraft,
                prompt: Text("http://127.0.0.1:7890")
            )
            .onSubmit {
                commitProxyDraft()
                proxyTestIsError = false
                proxyTestNotice = isProxyValid ? L10n.tr("common.saved", language: lang) : nil
            }
            .onChange(of: proxyURLDraft) { _, newValue in
                let trimmedNew = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedNew != coordinator.settings.networkProxy.customProxyURL {
                    proxyTestNotice = nil
                }
            }

            if !trimmedProxy.isEmpty && !isProxyValid {
                Label(L10n.tr("trans.proxy.invalid", language: lang), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    proxyNoticeLabel
                    Spacer()
                    proxyActionButtons(isProxyValid: isProxyValid)
                }
                VStack(alignment: .trailing, spacing: 6) {
                    proxyNoticeLabel
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        Spacer()
                        proxyActionButtons(isProxyValid: isProxyValid)
                    }
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    proxyNoticeLabel
                    Spacer()
                    testOnlyProxyButton
                }
                VStack(alignment: .trailing, spacing: 6) {
                    proxyNoticeLabel
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        Spacer()
                        testOnlyProxyButton
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var proxyNoticeLabel: some View {
        if isTestingProxy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("trans.proxy.testing", language: lang))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if let notice = proxyTestNotice {
            Text(notice)
                .font(.caption)
                .foregroundStyle(proxyTestIsError ? .orange : .green)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var testOnlyProxyButton: some View {
        Button(L10n.tr("trans.proxy.test", language: lang)) {
            runProxyTest()
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(isTestingProxy)
    }

    @ViewBuilder
    private func proxyActionButtons(isProxyValid: Bool) -> some View {
        Button(L10n.tr("trans.openai.save_config", language: lang)) {
            commitProxyDraft()
            proxyTestIsError = false
            proxyTestNotice = L10n.tr("common.saved", language: lang)
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(!isProxyValid)

        Button(L10n.tr("trans.proxy.test", language: lang)) {
            commitProxyDraft()
            runProxyTest()
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
        .disabled(!isProxyValid || isTestingProxy)
    }

    private func commitProxyDraft() {
        Self.commitProxyValue(proxyURLDraft, coordinator: coordinator)
        proxyURLDraft = coordinator.settings.networkProxy.customProxyURL
    }

    @MainActor
    private static func commitProxyValue(_ rawDraft: String, coordinator: AppCoordinator) {
        let trimmedProxy = rawDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedProxy: String? = {
            if trimmedProxy.isEmpty { return "" }
            return TranslationProxyEndpoint.parse(trimmedProxy)?.normalizedURLString
        }()
        guard let proxy = normalizedProxy, proxy != coordinator.settings.networkProxy.customProxyURL else {
            return
        }
        coordinator.updateSettings { s in
            s.networkProxy.customProxyURL = proxy
        }
    }

    private func runProxyTest() {
        proxyTestTask?.cancel()
        isTestingProxy = true
        proxyTestNotice = nil
        let proxyConfig = coordinator.settings.networkProxy
        let translationConfig = coordinator.settings.translation.onlineConfig
        let currentLang = lang
        proxyTestTask = Task { @MainActor in
            async let googleOutcome = OnlineTranslationProvider.testProxyConnection(config: translationConfig)
            async let githubOutcome = UpdateManager.shared.testGitHubConnectivity(proxy: proxyConfig)
            let (googleRes, githubRes) = await (googleOutcome, githubOutcome)
            guard !Task.isCancelled else { return }
            isTestingProxy = false
            switch (googleRes, githubRes) {
            case (.success(let gMs), .success(let ghMs)):
                proxyTestIsError = false
                proxyTestNotice = L10n.tr("general.proxy.test_both_ok", language: currentLang, gMs, ghMs)
            case (.success(let gMs), .failure(let ghErr)):
                proxyTestIsError = true
                proxyTestNotice = L10n.tr("general.proxy.test_google_only", language: currentLang, gMs, ghErr.localizedDescription)
            case (.failure(let gErr), .success(let ghMs)):
                proxyTestIsError = true
                proxyTestNotice = L10n.tr("general.proxy.test_github_only", language: currentLang, ghMs, gErr.localizedDescription)
            case (.failure(let gErr), .failure(let ghErr)):
                proxyTestIsError = true
                proxyTestNotice = L10n.tr("general.proxy.test_both_failed", language: currentLang, gErr.localizedDescription, ghErr.localizedDescription)
            }
        }
    }
}
