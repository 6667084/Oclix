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
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if !coordinator.settings.enableRightClickModule {
                    GroupBox {
                        HStack(spacing: 12) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(L10n.tr("rc.module_disabled_banner", language: lang))
                                .font(.caption)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer()
                            Button(L10n.tr("rc.enable_module_now", language: lang)) {
                                coordinator.updateSettings { $0.enableRightClickModule = true }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(6)
                    }
                }

                // Header & global style
                GroupBox {
                    VStack(alignment: .leading, spacing: 12) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                Text(L10n.tr("rc.icon_style", language: lang))
                                    .font(.headline)
                                    .fixedSize()
                                Spacer(minLength: 12)
                                iconStylePicker
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text(L10n.tr("rc.icon_style", language: lang))
                                    .font(.headline)
                                iconStylePicker
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                Task { await coordinator.rescanInstalledAppsAsync() }
                            } label: {
                                HStack(spacing: 5) {
                                    if coordinator.isScanningApps {
                                        ProgressView().controlSize(.small)
                                    }
                                    Text(L10n.tr("rc.scan_apps", language: lang))
                                }
                            }
                            .disabled(coordinator.isScanningApps)

                            Button(L10n.tr("rc.add_app", language: lang)) {
                                pickExternalApp()
                            }

                            Spacer()

                            Button(L10n.tr("rc.sync_finder", language: lang)) {
                                coordinator.pingFinderSnapshotChanged(showFeedback: true)
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(6)
                }

                // External Apps (ID-based ForEach + async icon cache + edit sheet + missing path badge)
                GroupBox(L10n.tr("rc.open_with", language: lang)) {
                    let _ = iconCache.revision
                    VStack(spacing: 8) {
                        let apps = coordinator.settings.rightClick.externalApps
                        if apps.isEmpty {
                            Text(L10n.tr("rc.empty_apps", language: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                        } else {
                            ForEach(apps) { app in
                                let existsOnDisk = FileManager.default.fileExists(atPath: app.appPath)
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
                                    .accessibilityLabel(app.name)

                                    Image(nsImage: iconCache.icon(forPath: app.appPath))
                                        .resizable()
                                        .frame(width: 20, height: 20)
                                        .opacity(existsOnDisk ? 1.0 : 0.45)

                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 6) {
                                            Text(app.name)
                                                .font(.system(size: 13, weight: .semibold))
                                            if !existsOnDisk {
                                                Text(L10n.tr("rc.app_missing_badge", language: lang))
                                                    .font(.caption2.weight(.semibold))
                                                    .padding(.horizontal, 5)
                                                    .padding(.vertical, 1)
                                                    .background(Color.orange.opacity(0.15), in: Capsule())
                                                    .foregroundStyle(.orange)
                                            }
                                        }
                                        Text(app.appPath)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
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
                                    .fixedSize()
                                    .accessibilityLabel("\(app.name) \(L10n.tr("rc.placement_label", language: lang))")

                                    Button {
                                        editingApp = app
                                    } label: {
                                        Image(systemName: "pencil")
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
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(L10n.tr("common.delete", language: lang))
                                    .help(L10n.tr("common.delete", language: lang))
                                }
                                if app.id != apps.last?.id {
                                    Divider()
                                }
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
                            let itemTitle = L10n.tr(item.kind.localizationKey, language: lang)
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
                                .accessibilityLabel(itemTitle)

                                Image(systemName: item.kind.symbolName)
                                    .frame(width: 20)
                                    .foregroundStyle(Color.accentColor)

                                Text(itemTitle)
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
                                .fixedSize()
                                .accessibilityLabel("\(itemTitle) \(L10n.tr("rc.placement_label", language: lang))")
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
                            .fixedSize()
                            .accessibilityLabel(L10n.tr("rc.new_file", language: lang))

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
                                        .accessibilityLabel(L10n.tr("common.delete", language: lang))
                                        .help(L10n.tr("common.delete", language: lang))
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
                            .fixedSize()
                            .accessibilityLabel(L10n.tr("rc.quick_folders", language: lang))

                            Button(L10n.tr("rc.add_folder", language: lang)) {
                                pickQuickFolder()
                            }
                            .controlSize(.small)
                        }

                        if coordinator.settings.rightClick.quickFolders.isEmpty {
                            Text(L10n.tr("rc.empty_folders", language: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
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
                                    .accessibilityLabel(folder.name)

                                    Image(systemName: "folder.fill").foregroundStyle(.blue)
                                    VStack(alignment: .leading) {
                                        Text(folder.name).font(.system(size: 13, weight: .medium))
                                        Text(folder.path).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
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
                                    .accessibilityLabel(L10n.tr("common.delete", language: lang))
                                    .help(L10n.tr("common.delete", language: lang))
                                }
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
                            .fixedSize()
                            .accessibilityLabel(L10n.tr("rc.custom_shell", language: lang))

                            Button(L10n.tr("rc.add_shell", language: lang)) {
                                showingAddShell.toggle()
                            }
                            .controlSize(.small)
                        }

                        if showingAddShell {
                            let canSubmit = !newShellName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                && !newShellScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            VStack(alignment: .leading, spacing: 8) {
                                TextField(L10n.tr("rc.shell.name_placeholder", language: lang), text: $newShellName)
                                    .textFieldStyle(.roundedBorder)
                                TextField(L10n.tr("rc.shell.script_placeholder", language: lang), text: $newShellScript)
                                    .textFieldStyle(.roundedBorder)
                                HStack {
                                    Toggle(L10n.tr("rc.shell.run_in_terminal", language: lang), isOn: $newShellInTerminal)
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
                            .padding(8)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 8))
                        }

                        if coordinator.settings.rightClick.customShellActions.isEmpty && !showingAddShell {
                            Text(L10n.tr("rc.empty_shells", language: lang))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 4)
                        } else {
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
                                    .accessibilityLabel(sh.name)

                                    VStack(alignment: .leading) {
                                        Text(sh.name).font(.system(size: 13, weight: .medium))
                                        Text(sh.script).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    Spacer()

                                    Button {
                                        editingShell = sh
                                    } label: {
                                        Image(systemName: "pencil")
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
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityLabel(L10n.tr("common.delete", language: lang))
                                    .help(L10n.tr("common.delete", language: lang))
                                }
                            }
                        }
                    }
                    .padding(6)
                }
            }
            .frame(maxWidth: 900, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .center)
        }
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

    private var iconStylePicker: some View {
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
        .fixedSize()
        .accessibilityLabel(L10n.tr("rc.icon_style", language: lang))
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

private struct ExternalAppEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let original: ExternalAppItem
    let language: AppLanguage
    let onSave: (ExternalAppItem) -> Void

    @State private var name: String
    @State private var isTerminal: Bool
    @State private var terminalOpenMode: TerminalOpenMode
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
        let joinedArgs = app.argumentsList.isEmpty ? app.arguments : app.argumentsList.joined(separator: " ")
        _arguments = State(initialValue: joinedArgs)
        let envLines = app.environmentVariables.keys.sorted().map { "\($0)=\(app.environmentVariables[$0] ?? "")" }.joined(separator: "\n")
        _envText = State(initialValue: envLines)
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
