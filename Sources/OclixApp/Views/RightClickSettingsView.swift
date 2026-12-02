import AppKit
import OclixCore
import SwiftUI
import UniformTypeIdentifiers

public struct RightClickSettingsView: View {
    @ObservedObject public var coordinator: AppCoordinator
    @State private var newShellName = ""
    @State private var newShellScript = ""
    @State private var newShellInTerminal = false
    @State private var showingAddShell = false

    public init(coordinator: AppCoordinator) {
        self.coordinator = coordinator
    }

    private var lang: AppLanguage { coordinator.settings.language }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Header & global style
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(L10n.tr("rc.icon_style", language: lang)).font(.headline)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { coordinator.settings.rightClick.iconStyle },
                                set: { val in coordinator.updateSettings { $0.rightClick.iconStyle = val } }
                            )) {
                                Text(L10n.tr("rc.icon_style.original", language: lang)).tag(MenuIconStyle.original)
                                Text(L10n.tr("rc.icon_style.monochrome", language: lang)).tag(MenuIconStyle.monochrome)
                                Text(L10n.tr("rc.icon_style.none", language: lang)).tag(MenuIconStyle.none)
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .frame(width: 320)
                        }

                        HStack {
                            Button(L10n.tr("rc.scan_apps", language: lang)) {
                                coordinator.rescanInstalledApps()
                            }
                            Button(L10n.tr("rc.add_app", language: lang)) {
                                pickExternalApp()
                            }
                            Spacer()
                            Button(L10n.tr("rc.sync_finder", language: lang)) {
                                coordinator.pingFinderSnapshotChanged()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(6)
                }

                // External Apps (ID-based ForEach prevents Index-Out-Of-Range crashes on delete)
                GroupBox(L10n.tr("rc.open_with", language: lang)) {
                    VStack(spacing: 8) {
                        let apps = coordinator.settings.rightClick.externalApps
                        ForEach(apps) { app in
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

                                Image(nsImage: NSWorkspace.shared.icon(forFile: app.appPath))
                                    .resizable()
                                    .frame(width: 20, height: 20)

                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.name).font(.system(size: 13, weight: .semibold))
                                    Text(app.appPath).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                }

                                Spacer()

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
                                .frame(width: 140)

                                Button(role: .destructive) {
                                    coordinator.updateSettings { s in
                                        s.rightClick.externalApps.removeAll { $0.id == app.id }
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                            if app.id != apps.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(6)
                }

                // Built-in Actions (including Finder -> OCR / Translate bridge)
                GroupBox(L10n.tr("settings.rightclick", language: lang)) {
                    VStack(spacing: 8) {
                        let actions = coordinator.settings.rightClick.builtInActions
                        ForEach(actions) { item in
                            HStack {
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

                                Image(systemName: item.kind.symbolName)
                                    .frame(width: 20)
                                    .foregroundStyle(Color.accentColor)

                                Text(L10n.tr(item.kind.localizationKey, language: lang))
                                    .font(.system(size: 13, weight: .medium))

                                Spacer()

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
                                .frame(width: 140)
                            }
                            if item.id != actions.last?.id {
                                Divider()
                            }
                        }
                    }
                    .padding(6)
                }

                // New File Templates
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(L10n.tr("rc.new_file", language: lang)).font(.headline)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { coordinator.settings.rightClick.newFilePlacement },
                                set: { val in coordinator.updateSettings { $0.rightClick.newFilePlacement = val } }
                            )) {
                                Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                                Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                            }
                            .labelsHidden()
                            .frame(width: 140)

                            Button(L10n.tr("rc.add_template", language: lang)) {
                                pickCustomTemplate()
                            }
                            .controlSize(.small)
                        }

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(coordinator.settings.rightClick.fileTemplates) { tpl in
                                HStack {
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
                                    Spacer()
                                    if tpl.customTemplatePath != nil {
                                        Button(role: .destructive) {
                                            coordinator.updateSettings { s in
                                                s.rightClick.fileTemplates.removeAll { $0.id == tpl.id }
                                            }
                                        } label: {
                                            Image(systemName: "trash")
                                        }
                                        .buttonStyle(.borderless)
                                    }
                                }
                            }
                        }
                    }
                    .padding(6)
                }

                // Quick Access Folders
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(L10n.tr("rc.quick_folders", language: lang)).font(.headline)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { coordinator.settings.rightClick.quickFoldersPlacement },
                                set: { val in coordinator.updateSettings { $0.rightClick.quickFoldersPlacement = val } }
                            )) {
                                Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                                Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                            }
                            .labelsHidden()
                            .frame(width: 140)

                            Button(L10n.tr("rc.add_folder", language: lang)) {
                                pickQuickFolder()
                            }
                            .controlSize(.small)
                        }

                        ForEach(coordinator.settings.rightClick.quickFolders) { folder in
                            HStack {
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
                                Image(systemName: "folder.fill").foregroundStyle(.blue)
                                VStack(alignment: .leading) {
                                    Text(folder.name).font(.system(size: 13, weight: .medium))
                                    Text(folder.path).font(.caption2).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    coordinator.updateSettings { s in
                                        s.rightClick.quickFolders.removeAll { $0.id == folder.id }
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .padding(6)
                }

                // Custom Shell Actions
                GroupBox {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(L10n.tr("rc.custom_shell", language: lang)).font(.headline)
                            Spacer()
                            Picker("", selection: Binding(
                                get: { coordinator.settings.rightClick.customShellPlacement },
                                set: { val in coordinator.updateSettings { $0.rightClick.customShellPlacement = val } }
                            )) {
                                Text(L10n.tr("rc.placement.top", language: lang)).tag(MenuPlacement.topLevel)
                                Text(L10n.tr("rc.placement.submenu", language: lang)).tag(MenuPlacement.submenu)
                            }
                            .labelsHidden()
                            .frame(width: 140)

                            Button(L10n.tr("rc.add_shell", language: lang)) {
                                showingAddShell.toggle()
                            }
                            .controlSize(.small)
                        }

                        if showingAddShell {
                            VStack(alignment: .leading, spacing: 8) {
                                TextField(L10n.tr("rc.shell.name_placeholder", language: lang), text: $newShellName)
                                    .textFieldStyle(.roundedBorder)
                                TextField(L10n.tr("rc.shell.script_placeholder", language: lang), text: $newShellScript)
                                    .textFieldStyle(.roundedBorder)
                                HStack {
                                    Toggle(L10n.tr("rc.shell.run_in_terminal", language: lang), isOn: $newShellInTerminal)
                                    Spacer()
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
                                        showingAddShell = false
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .controlSize(.small)
                                }
                            }
                            .padding(8)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }

                        ForEach(coordinator.settings.rightClick.customShellActions) { sh in
                            HStack {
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
                                VStack(alignment: .leading) {
                                    Text(sh.name).font(.system(size: 13, weight: .medium))
                                    Text(sh.script).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    coordinator.updateSettings { s in
                                        s.rightClick.customShellActions.removeAll { $0.id == sh.id }
                                    }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .padding(20)
        }
    }

    private func pickExternalApp() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        if panel.runModal() == .OK, let url = panel.url {
            let bundle = Bundle(url: url)
            let name = url.deletingPathExtension().lastPathComponent
            let bid = bundle?.bundleIdentifier ?? name
            let item = ExternalAppItem(name: name, bundleIdentifier: bid, appPath: url.path)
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
