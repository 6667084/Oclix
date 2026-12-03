import AppKit
import OclixCore
import SwiftUI
import UniformTypeIdentifiers

public struct RightClickSettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @ObservedObject private var iconCache = AppIconCache.shared
    @State private var newShellName = ""
    @State private var newShellScript = ""
    @State private var newShellInTerminal = false
    @State private var showingAddShell = false
    @State private var editingApp: ExternalAppItem? = nil
    @State private var editingShell: CustomShellAction? = nil

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        Form {
            // Core right-click settings
            Section {
                Toggle(L10n.tr("module.rightclick", language: lang), isOn: Binding(
                    get: { coordinator.settings.enableRightClickModule },
                    set: { val in coordinator.updateSettings { $0.enableRightClickModule = val } }
                ))

                Picker(L10n.tr("rc.icon_style", language: lang), selection: Binding(
                    get: { coordinator.settings.rightClick.iconStyle },
                    set: { val in coordinator.updateSettings { $0.rightClick.iconStyle = val } }
                )) {
                    Text(L10n.tr("rc.icon_style.original", language: lang)).tag(MenuIconStyle.original)
                    Text(L10n.tr("rc.icon_style.monochrome", language: lang)).tag(MenuIconStyle.monochrome)
                    Text(L10n.tr("rc.icon_style.none", language: lang)).tag(MenuIconStyle.none)
                }
                .pickerStyle(.segmented)

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        scanAppsButton
                        addAppButton
                        Spacer()
                        syncFinderButton
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            scanAppsButton
                            addAppButton
                        }
                        syncFinderButton
                    }
                }
            }

            // Menu Section Ordering
            Section {
                let sections = RightClickSectionKind.normalize(coordinator.settings.rightClick.sectionOrder)
                ForEach(Array(sections.enumerated()), id: \.element.id) { idx, section in
                    HStack(spacing: 10) {
                        Text("\(idx + 1)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 16, alignment: .trailing)

                        Image(systemName: section.symbolName)
                            .frame(width: 18)
                            .foregroundStyle(.secondary)

                        Text(L10n.tr(section.localizationKey, language: lang))
                            .font(.system(size: 13))

                        Spacer()

                        reorderButtons(
                            index: idx,
                            count: sections.count,
                            onMoveUp: {
                                coordinator.updateSettings { s in
                                    var order = RightClickSectionKind.normalize(s.rightClick.sectionOrder)
                                    guard idx > 0 && idx < order.count else { return }
                                    order.swapAt(idx, idx - 1)
                                    s.rightClick.sectionOrder = order
                                }
                            },
                            onMoveDown: {
                                coordinator.updateSettings { s in
                                    var order = RightClickSectionKind.normalize(s.rightClick.sectionOrder)
                                    guard idx >= 0 && idx + 1 < order.count else { return }
                                    order.swapAt(idx, idx + 1)
                                    s.rightClick.sectionOrder = order
                                }
                            }
                        )
                    }
                }
            } header: {
                HStack(spacing: 8) {
                    Text(L10n.tr("rc.section_order", language: lang))
                    Spacer()
                    Button(L10n.tr("rc.order_reset", language: lang)) {
                        coordinator.updateSettings { s in
                            s.rightClick.sectionOrder = RightClickSectionKind.defaultOrder
                        }
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }

            // External Apps
            Section(L10n.tr("rc.open_with", language: lang)) {
                let _ = iconCache.revision
                let apps = coordinator.settings.rightClick.externalApps
                if apps.isEmpty {
                    Text(L10n.tr("rc.empty_apps", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(apps.enumerated()), id: \.element.id) { idx, app in
                        let existsOnDisk = iconCache.exists(forPath: app.appPath)
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: {
                                    coordinator.settings.rightClick.externalApps
                                        .first(where: { $0.id == app.id })?.isEnabled ?? app.isEnabled
                                },
                                set: { val in
                                    coordinator.updateSettings { s in
                                        if let i = s.rightClick.externalApps.firstIndex(where: { $0.id == app.id }) {
                                            s.rightClick.externalApps[i].isEnabled = val
                                        }
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(app.name)

                            Image(nsImage: iconCache.icon(forPath: app.appPath))
                                .resizable()
                                .frame(width: 18, height: 18)
                                .opacity(existsOnDisk ? 1.0 : 0.4)

                            VStack(alignment: .leading, spacing: 1) {
                                HStack(spacing: 5) {
                                    Text(app.name)
                                        .font(.system(size: 13, weight: .medium))
                                    if !existsOnDisk {
                                        Circle()
                                            .fill(Color.orange)
                                            .frame(width: 6, height: 6)
                                            .help(L10n.tr("rc.app_missing_badge", language: lang))
                                            .accessibilityLabel(L10n.tr("rc.app_missing_badge", language: lang))
                                    }
                                }
                                Text(app.appPath)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }

                            Spacer(minLength: 6)

                            Picker("", selection: Binding(
                                get: {
                                    coordinator.settings.rightClick.externalApps
                                        .first(where: { $0.id == app.id })?.placement ?? app.placement
                                },
                                set: { val in
                                    coordinator.updateSettings { s in
                                        if let i = s.rightClick.externalApps.firstIndex(where: { $0.id == app.id }) {
                                            s.rightClick.externalApps[i].placement = val
                                        }
                                    }
                                }
                            )) {
                                Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                                Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                            }
                            .labelsHidden()
                            .fixedSize()
                            .accessibilityLabel("\(app.name) \(L10n.tr("rc.placement_label", language: lang))")

                            reorderButtons(
                                index: idx,
                                count: apps.count,
                                onMoveUp: {
                                    coordinator.updateSettings { s in
                                        guard idx > 0 && idx < s.rightClick.externalApps.count else { return }
                                        s.rightClick.externalApps.swapAt(idx, idx - 1)
                                    }
                                },
                                onMoveDown: {
                                    coordinator.updateSettings { s in
                                        guard idx >= 0 && idx + 1 < s.rightClick.externalApps.count else { return }
                                        s.rightClick.externalApps.swapAt(idx, idx + 1)
                                    }
                                }
                            )

                            Button {
                                editingApp = app
                            } label: {
                                Image(systemName: "pencil")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.tr("common.edit", language: lang))
                            .help(L10n.tr("common.edit", language: lang))

                            Button(role: .destructive) {
                                coordinator.updateSettings { s in
                                    s.rightClick.externalApps.removeAll { $0.id == app.id }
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

            // Built-in Actions
            Section(L10n.tr("rc.builtin_actions", language: lang)) {
                let builtIns = coordinator.settings.rightClick.builtInActions
                ForEach(Array(builtIns.enumerated()), id: \.element.id) { idx, item in
                    let itemTitle = L10n.tr(item.kind.localizationKey, language: lang)
                    HStack(spacing: 10) {
                        Toggle("", isOn: Binding(
                            get: {
                                coordinator.settings.rightClick.builtInActions
                                    .first(where: { $0.kind == item.kind })?.isEnabled ?? item.isEnabled
                            },
                            set: { val in
                                coordinator.updateSettings { s in
                                    if let i = s.rightClick.builtInActions.firstIndex(where: { $0.kind == item.kind }) {
                                        s.rightClick.builtInActions[i].isEnabled = val
                                    }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.checkbox)
                        .accessibilityLabel(itemTitle)

                        Image(systemName: item.kind.symbolName)
                            .frame(width: 18)
                            .foregroundStyle(.secondary)

                        Text(itemTitle)
                            .font(.system(size: 13))

                        Spacer(minLength: 6)

                        Picker("", selection: Binding(
                            get: {
                                coordinator.settings.rightClick.builtInActions
                                    .first(where: { $0.kind == item.kind })?.placement ?? item.placement
                            },
                            set: { val in
                                coordinator.updateSettings { s in
                                    if let i = s.rightClick.builtInActions.firstIndex(where: { $0.kind == item.kind }) {
                                        s.rightClick.builtInActions[i].placement = val
                                    }
                                }
                            }
                        )) {
                            Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                            Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                        }
                        .labelsHidden()
                        .fixedSize()
                        .accessibilityLabel("\(itemTitle) \(L10n.tr("rc.placement_label", language: lang))")

                        reorderButtons(
                            index: idx,
                            count: builtIns.count,
                            onMoveUp: {
                                coordinator.updateSettings { s in
                                    guard idx > 0 && idx < s.rightClick.builtInActions.count else { return }
                                    s.rightClick.builtInActions.swapAt(idx, idx - 1)
                                }
                            },
                            onMoveDown: {
                                coordinator.updateSettings { s in
                                    guard idx >= 0 && idx + 1 < s.rightClick.builtInActions.count else { return }
                                    s.rightClick.builtInActions.swapAt(idx, idx + 1)
                                }
                            }
                        )
                    }
                }
            }

            // New File Templates
            Section {
                let templates = coordinator.settings.rightClick.fileTemplates
                ForEach(Array(templates.enumerated()), id: \.element.id) { idx, tpl in
                    HStack(spacing: 10) {
                        Toggle(tpl.localizedName(language: lang), isOn: Binding(
                            get: {
                                coordinator.settings.rightClick.fileTemplates
                                    .first(where: { $0.id == tpl.id })?.isEnabled ?? tpl.isEnabled
                            },
                            set: { val in
                                coordinator.updateSettings { s in
                                    if let i = s.rightClick.fileTemplates.firstIndex(where: { $0.id == tpl.id }) {
                                        s.rightClick.fileTemplates[i].isEnabled = val
                                    }
                                }
                            }
                        ))
                        .toggleStyle(.checkbox)

                        Spacer()

                        reorderButtons(
                            index: idx,
                            count: templates.count,
                            onMoveUp: {
                                coordinator.updateSettings { s in
                                    guard idx > 0 && idx < s.rightClick.fileTemplates.count else { return }
                                    s.rightClick.fileTemplates.swapAt(idx, idx - 1)
                                }
                            },
                            onMoveDown: {
                                coordinator.updateSettings { s in
                                    guard idx >= 0 && idx + 1 < s.rightClick.fileTemplates.count else { return }
                                    s.rightClick.fileTemplates.swapAt(idx, idx + 1)
                                }
                            }
                        )

                        if tpl.customTemplatePath != nil {
                            Button(role: .destructive) {
                                coordinator.updateSettings { s in
                                    s.rightClick.fileTemplates.removeAll { $0.id == tpl.id }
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
            } header: {
                HStack(spacing: 8) {
                    Text(L10n.tr("rc.new_file", language: lang))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { coordinator.settings.rightClick.newFilePlacement },
                        set: { val in coordinator.updateSettings { $0.rightClick.newFilePlacement = val } }
                    )) {
                        Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                        Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("\(L10n.tr("rc.new_file", language: lang)) \(L10n.tr("rc.placement_label", language: lang))")

                    Button(L10n.tr("rc.add_template", language: lang)) {
                        pickCustomTemplate()
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }

            // Quick Access Folders
            Section {
                let folders = coordinator.settings.rightClick.quickFolders
                if folders.isEmpty {
                    Text(L10n.tr("rc.empty_folders", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(folders.enumerated()), id: \.element.id) { idx, folder in
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: {
                                    coordinator.settings.rightClick.quickFolders
                                        .first(where: { $0.id == folder.id })?.isEnabled ?? folder.isEnabled
                                },
                                set: { val in
                                    coordinator.updateSettings { s in
                                        if let i = s.rightClick.quickFolders.firstIndex(where: { $0.id == folder.id }) {
                                            s.rightClick.quickFolders[i].isEnabled = val
                                        }
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(folder.name)

                            Image(systemName: "folder")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(folder.name).font(.system(size: 13, weight: .medium))
                                Text(folder.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                            }
                            Spacer()

                            reorderButtons(
                                index: idx,
                                count: folders.count,
                                onMoveUp: {
                                    coordinator.updateSettings { s in
                                        guard idx > 0 && idx < s.rightClick.quickFolders.count else { return }
                                        s.rightClick.quickFolders.swapAt(idx, idx - 1)
                                    }
                                },
                                onMoveDown: {
                                    coordinator.updateSettings { s in
                                        guard idx >= 0 && idx + 1 < s.rightClick.quickFolders.count else { return }
                                        s.rightClick.quickFolders.swapAt(idx, idx + 1)
                                    }
                                }
                            )

                            Button(role: .destructive) {
                                coordinator.updateSettings { s in
                                    s.rightClick.quickFolders.removeAll { $0.id == folder.id }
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
            } header: {
                HStack(spacing: 8) {
                    Text(L10n.tr("rc.quick_folders", language: lang))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { coordinator.settings.rightClick.quickFoldersPlacement },
                        set: { val in coordinator.updateSettings { $0.rightClick.quickFoldersPlacement = val } }
                    )) {
                        Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                        Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("\(L10n.tr("rc.quick_folders", language: lang)) \(L10n.tr("rc.placement_label", language: lang))")

                    Button(L10n.tr("rc.add_folder", language: lang)) {
                        pickQuickFolder()
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }

            // Custom Shell Actions
            Section {
                if showingAddShell {
                    let canSubmit = !newShellName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        && !newShellScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(L10n.tr("rc.shell.name_placeholder", language: lang), text: $newShellName)
                            .textFieldStyle(.roundedBorder)
                        TextField(L10n.tr("rc.shell.script_placeholder", language: lang), text: $newShellScript)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12, design: .monospaced))
                        HStack {
                            Toggle(L10n.tr("rc.shell.run_in_terminal", language: lang), isOn: $newShellInTerminal)
                                .toggleStyle(.checkbox)
                            Spacer()
                            Button(L10n.tr("common.cancel", language: lang)) {
                                newShellName = ""
                                newShellScript = ""
                                newShellInTerminal = false
                                showingAddShell = false
                            }
                            .controlSize(.small)

                            Button(L10n.tr("common.ok", language: lang)) {
                                let trimmedName = newShellName.trimmingCharacters(in: .whitespacesAndNewlines)
                                let trimmedScript = newShellScript.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmedName.isEmpty, !trimmedScript.isEmpty else { return }
                                let item = CustomShellAction(
                                    name: trimmedName,
                                    script: trimmedScript,
                                    runInTerminal: newShellInTerminal
                                )
                                coordinator.updateSettings { $0.rightClick.customShellActions.append(item) }
                                newShellName = ""
                                newShellScript = ""
                                newShellInTerminal = false
                                showingAddShell = false
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(!canSubmit)
                        }
                    }
                    .padding(.vertical, 4)
                }

                let shells = coordinator.settings.rightClick.customShellActions
                if shells.isEmpty && !showingAddShell {
                    Text(L10n.tr("rc.empty_shells", language: lang))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(shells.enumerated()), id: \.element.id) { idx, sh in
                        HStack(spacing: 10) {
                            Toggle("", isOn: Binding(
                                get: {
                                    coordinator.settings.rightClick.customShellActions
                                        .first(where: { $0.id == sh.id })?.isEnabled ?? sh.isEnabled
                                },
                                set: { val in
                                    coordinator.updateSettings { s in
                                        if let i = s.rightClick.customShellActions.firstIndex(where: { $0.id == sh.id }) {
                                            s.rightClick.customShellActions[i].isEnabled = val
                                        }
                                    }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.checkbox)
                            .accessibilityLabel(sh.name)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(sh.name).font(.system(size: 13, weight: .medium))
                                Text(sh.script).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()

                            reorderButtons(
                                index: idx,
                                count: shells.count,
                                onMoveUp: {
                                    coordinator.updateSettings { s in
                                        guard idx > 0 && idx < s.rightClick.customShellActions.count else { return }
                                        s.rightClick.customShellActions.swapAt(idx, idx - 1)
                                    }
                                },
                                onMoveDown: {
                                    coordinator.updateSettings { s in
                                        guard idx >= 0 && idx + 1 < s.rightClick.customShellActions.count else { return }
                                        s.rightClick.customShellActions.swapAt(idx, idx + 1)
                                    }
                                }
                            )

                            Button {
                                editingShell = sh
                            } label: {
                                Image(systemName: "pencil")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(L10n.tr("common.edit", language: lang))
                            .help(L10n.tr("common.edit", language: lang))

                            Button(role: .destructive) {
                                coordinator.updateSettings { s in
                                    s.rightClick.customShellActions.removeAll { $0.id == sh.id }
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
            } header: {
                HStack(spacing: 8) {
                    Text(L10n.tr("rc.custom_shell", language: lang))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { coordinator.settings.rightClick.customShellPlacement },
                        set: { val in coordinator.updateSettings { $0.rightClick.customShellPlacement = val } }
                    )) {
                        Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                        Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityLabel("\(L10n.tr("rc.custom_shell", language: lang)) \(L10n.tr("rc.placement_label", language: lang))")

                    Button(L10n.tr("rc.add_shell", language: lang)) {
                        showingAddShell.toggle()
                    }
                    .controlSize(.small)
                    .fixedSize()
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editingApp) { app in
            ExternalAppEditSheet(app: app, language: lang) { updated in
                coordinator.updateSettings { s in
                    if let idx = s.rightClick.externalApps.firstIndex(where: { $0.id == updated.id }) {
                        s.rightClick.externalApps[idx] = updated
                    }
                }
            }
        }
        .sheet(item: $editingShell) { shell in
            ShellActionEditSheet(shell: shell, language: lang) { updated in
                coordinator.updateSettings { s in
                    if let idx = s.rightClick.customShellActions.firstIndex(where: { $0.id == updated.id }) {
                        s.rightClick.customShellActions[idx] = updated
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func reorderButtons(
        index: Int,
        count: Int,
        onMoveUp: @escaping () -> Void,
        onMoveDown: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 2) {
            Button(action: onMoveUp) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .disabled(index <= 0)
            .help(L10n.tr("rc.move_up", language: lang))
            .accessibilityLabel(L10n.tr("rc.move_up", language: lang))

            Button(action: onMoveDown) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10.5, weight: .semibold))
                    .frame(width: 18, height: 18)
            }
            .buttonStyle(.borderless)
            .disabled(index >= count - 1)
            .help(L10n.tr("rc.move_down", language: lang))
            .accessibilityLabel(L10n.tr("rc.move_down", language: lang))
        }
        .foregroundStyle(.secondary)
    }

    private var scanAppsButton: some View {
        Button {
            Task { await coordinator.rescanInstalledAppsAsync() }
        } label: {
            HStack(spacing: 5) {
                if coordinator.isScanningApps {
                    ProgressView().controlSize(.mini)
                }
                Text(L10n.tr("rc.scan_apps", language: lang))
            }
        }
        .controlSize(.small)
        .fixedSize()
        .disabled(coordinator.isScanningApps)
    }

    private var addAppButton: some View {
        Button(L10n.tr("rc.add_app", language: lang)) {
            pickExternalApp()
        }
        .controlSize(.small)
        .fixedSize()
    }

    private var syncFinderButton: some View {
        Button(L10n.tr("rc.sync_finder", language: lang)) {
            coordinator.pingFinderSnapshotChanged(showFeedback: true)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.small)
        .fixedSize()
    }

    private func pickExternalApp() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let rawURL = panel.url {
            let url = rawURL.standardizedFileURL
            let bundle = Bundle(url: url)
            let name = url.deletingPathExtension().lastPathComponent
            let bid = bundle?.bundleIdentifier ?? ""

            let alreadyExists = coordinator.settings.rightClick.externalApps.contains { existing in
                let samePath = URL(fileURLWithPath: existing.appPath).standardizedFileURL.path == url.path
                let sameBID = !bid.isEmpty && existing.bundleIdentifier == bid
                return samePath || sameBID
            }
            if alreadyExists {
                coordinator.toastController.showMessage(
                    L10n.tr("rc.app_already_exists", language: lang, name),
                    style: .info
                )
                return
            }

            let preset = PresetCatalog.knownApps.first { p in
                (!bid.isEmpty && p.bundleIdentifiers.contains(bid))
                    || p.candidatePaths.contains(url.path)
            }
            let item = ExternalAppItem(
                name: name,
                bundleIdentifier: bid,
                appPath: url.path,
                category: preset?.category ?? .custom,
                isTerminal: preset?.isTerminal ?? false,
                terminalOpenMode: (preset?.isTerminal ?? false) ? .automatic : .selectedTarget,
                contextMode: .automatic,
                placement: .topLevel,
                isEnabled: true,
                symbolName: preset?.symbolName ?? "app.dashed"
            )
            iconCache.invalidate(path: url.path)
            coordinator.updateSettings { $0.rightClick.externalApps.append(item) }
        }
    }

    private func pickQuickFolder() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        if panel.runModal() == .OK, let url = panel.url {
            let item = QuickFolderItem(name: url.lastPathComponent, path: url.path)
            coordinator.updateSettings { $0.rightClick.quickFolders.append(item) }
        }
    }

    private func pickCustomTemplate() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            let ext = url.pathExtension.isEmpty ? "txt" : url.pathExtension
            let name = url.lastPathComponent
            let tpl = FileTemplateItem(
                nameZh: name,
                nameEn: name,
                fileExtension: ext,
                customTemplatePath: url.path,
                isEnabled: true
            )
            coordinator.updateSettings { $0.rightClick.fileTemplates.append(tpl) }
        }
    }
}

private struct ExternalAppEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let original: ExternalAppItem
    let language: AppLanguage
    let onSave: (ExternalAppItem) -> Void

    @State private var name: String
    @State private var isTerminal: Bool
    @State private var terminalOpenMode: TerminalOpenMode
    @State private var contextMode: ExternalAppContextMode
    @State private var arguments: String
    @State private var envText: String
    @State private var argsError: String? = nil

    init(app: ExternalAppItem, language: AppLanguage, onSave: @escaping (ExternalAppItem) -> Void) {
        self.original = app
        self.language = language
        self.onSave = onSave
        _name = State(initialValue: app.name)
        _isTerminal = State(initialValue: app.isTerminal)
        _terminalOpenMode = State(initialValue: app.terminalOpenMode)
        _contextMode = State(initialValue: app.contextMode)
        let joinedArgs = app.argumentsList.isEmpty ? app.arguments : app.argumentsList.joined(separator: " ")
        _arguments = State(initialValue: joinedArgs)
        let envLines = app.environmentVariables.keys.sorted().map { "\($0)=\(app.environmentVariables[$0] ?? "")" }.joined(separator: "\n")
        _envText = State(initialValue: envLines)
    }

    private var autoDetectedSupportsFolder: Bool {
        var preview = original
        preview.name = name
        preview.isTerminal = isTerminal
        return AppContextCapabilityDetector.supportsFolderContext(for: preview)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("rc.edit_app.title", language: language))
                .font(.headline)

            Form {
                TextField(L10n.tr("rc.edit_app.name", language: language), text: $name)
                Toggle(L10n.tr("rc.edit_app.is_terminal", language: language), isOn: $isTerminal)
                if isTerminal {
                    Picker(L10n.tr("rc.edit_app.terminal_mode", language: language), selection: $terminalOpenMode) {
                        Text(L10n.tr("rc.edit_app.mode_auto", language: language)).tag(TerminalOpenMode.automatic)
                        Text(L10n.tr("rc.edit_app.mode_parent", language: language)).tag(TerminalOpenMode.parentFolder)
                        Text(L10n.tr("rc.edit_app.mode_target", language: language)).tag(TerminalOpenMode.selectedTarget)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker(L10n.tr("rc.edit_app.context_mode", language: language), selection: $contextMode) {
                        Text(L10n.tr("rc.edit_app.context.auto", language: language)).tag(ExternalAppContextMode.automatic)
                        Text(L10n.tr("rc.edit_app.context.both", language: language)).tag(ExternalAppContextMode.filesAndFolders)
                        Text(L10n.tr("rc.edit_app.context.files_only", language: language)).tag(ExternalAppContextMode.filesOnly)
                        Text(L10n.tr("rc.edit_app.context.folders_only", language: language)).tag(ExternalAppContextMode.foldersOnly)
                    }
                    if contextMode == .automatic {
                        Text(L10n.tr(
                            autoDetectedSupportsFolder ? "rc.edit_app.context.detected_both" : "rc.edit_app.context.detected_files",
                            language: language
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                TextField(L10n.tr("rc.edit_app.args", language: language), text: $arguments)
                    .font(.system(size: 12, design: .monospaced))
                    .onChange(of: arguments) { _, _ in argsError = nil }
                if let err = argsError {
                    Label(err, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("rc.edit_app.env", language: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $envText)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 70)
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(L10n.tr("common.cancel", language: language)) {
                    dismiss()
                }
                Button(L10n.tr("common.ok", language: language)) {
                    var updated = original
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedName.isEmpty { updated.name = trimmedName }
                    updated.isTerminal = isTerminal
                    updated.terminalOpenMode = terminalOpenMode
                    updated.contextMode = contextMode
                    let trimmedArgs = arguments.trimmingCharacters(in: .whitespacesAndNewlines)
                    do {
                        let parsedArgs = trimmedArgs.isEmpty ? [] : try ShellArgumentParser.parse(trimmedArgs)
                        updated.arguments = trimmedArgs
                        updated.argumentsList = parsedArgs
                    } catch {
                        argsError = error.localizedDescription
                        return
                    }
                    var parsedEnv: [String: String] = [:]
                    for line in envText.components(separatedBy: .newlines) {
                        let trimmed = line.trimmingCharacters(in: .whitespaces)
                        guard let eq = trimmed.firstIndex(of: "=") else { continue }
                        let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                        let v = String(trimmed[trimmed.index(after: eq)...])
                        if !k.isEmpty { parsedEnv[k] = v }
                    }
                    updated.environmentVariables = parsedEnv
                    onSave(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}

private struct ShellActionEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let original: CustomShellAction
    let language: AppLanguage
    let onSave: (CustomShellAction) -> Void

    @State private var name: String
    @State private var script: String
    @State private var runInTerminal: Bool

    init(shell: CustomShellAction, language: AppLanguage, onSave: @escaping (CustomShellAction) -> Void) {
        self.original = shell
        self.language = language
        self.onSave = onSave
        _name = State(initialValue: shell.name)
        _script = State(initialValue: shell.script)
        _runInTerminal = State(initialValue: shell.runInTerminal)
    }

    var body: some View {
        let canSave = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 14) {
            Text(L10n.tr("rc.edit_shell.title", language: language))
                .font(.headline)

            Form {
                TextField(L10n.tr("rc.shell.name_placeholder", language: language), text: $name)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("rc.shell.script_placeholder", language: language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextEditor(text: $script)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(height: 88)
                }
                Toggle(L10n.tr("rc.shell.run_in_terminal", language: language), isOn: $runInTerminal)
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button(L10n.tr("common.cancel", language: language)) {
                    dismiss()
                }
                Button(L10n.tr("common.ok", language: language)) {
                    var updated = original
                    updated.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.script = script.trimmingCharacters(in: .whitespacesAndNewlines)
                    updated.runInTerminal = runInTerminal
                    onSave(updated)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
            }
        }
        .padding(18)
        .frame(width: 460)
    }
}
