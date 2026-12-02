import AppKit
import ApplicationServices
import Foundation
import OclixCore

@MainActor
public final class FinderActionExecutor {
    public var onOCRFileURLs: (([URL]) -> Void)?
    public var onTranslateFileURLs: (([URL]) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onToastMessage: ((String) -> Void)?

    public init() {}

    public func execute(_ request: FinderActionRequest, settings: OclixSettings) {
        let urls = request.targetPaths.map { URL(fileURLWithPath: $0) }
        let directoryURL = request.directoryPath.map { URL(fileURLWithPath: $0) }
            ?? urls.first.map { isDirectory($0) ? $0 : $0.deletingLastPathComponent() }

        switch request.command {
        case .openWithApp:
            guard let appID = request.itemId,
                  let app = settings.rightClick.externalApps.first(where: { $0.id == appID }) else { return }
            open(targets: urls, directory: directoryURL, with: app)

        case .createNewFile:
            guard let tplID = request.itemId,
                  let template = settings.rightClick.fileTemplates.first(where: { $0.id == tplID }),
                  let dir = directoryURL else { return }
            createNewFile(template: template, in: dir, language: settings.language)

        case .copyPath:
            copyPaths(urls, fileNameOnly: false, language: settings.language)

        case .copyFileName:
            copyPaths(urls, fileNameOnly: true, language: settings.language)

        case .directDelete:
            directDelete(urls, skipConfirmation: request.skipConfirmation, language: settings.language)

        case .toggleHidden:
            toggleHidden(urls)

        case .openQuickFolder:
            guard let folderID = request.itemId,
                  let folder = settings.rightClick.quickFolders.first(where: { $0.id == folderID }) else { return }
            NSWorkspace.shared.open(URL(fileURLWithPath: folder.path))

        case .airDrop:
            guard !urls.isEmpty else { return }
            if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
                service.perform(withItems: urls)
            }

        case .runCustomShell:
            guard let shellID = request.itemId,
                  let action = settings.rightClick.customShellActions.first(where: { $0.id == shellID }) else { return }
            runShellAction(action, targets: urls, directory: directoryURL)

        case .ocrFiles:
            onOCRFileURLs?(urls)

        case .translateFiles:
            onTranslateFileURLs?(urls)

        case .openSettings:
            onOpenSettings?()
        }
    }

    private func open(targets: [URL], directory: URL?, with app: ExternalAppItem) {
        let appURL = URL(fileURLWithPath: app.appPath)
        guard FileManager.default.fileExists(atPath: appURL.path) else { return }

        var resolvedTargets = targets
        let shouldOpenParent: Bool
        switch app.terminalOpenMode {
        case .automatic:
            shouldOpenParent = app.isTerminal
        case .parentFolder:
            shouldOpenParent = true
        case .selectedTarget:
            shouldOpenParent = false
        }

        if shouldOpenParent {
            if let first = targets.first {
                resolvedTargets = [isDirectory(first) ? first : first.deletingLastPathComponent()]
            } else if let dir = directory {
                resolvedTargets = [dir]
            }
        } else if resolvedTargets.isEmpty, let dir = directory {
            resolvedTargets = [dir]
        }

        let config = NSWorkspace.OpenConfiguration()
        if !app.arguments.trimmingCharacters(in: .whitespaces).isEmpty {
            config.arguments = parseShellArguments(app.arguments)
        }
        if !app.environmentVariables.isEmpty {
            config.environment = app.environmentVariables
        }
        config.activates = true

        NSWorkspace.shared.open(resolvedTargets, withApplicationAt: appURL, configuration: config)
    }

    private func createNewFile(template: FileTemplateItem, in directory: URL, language: AppLanguage) {
        let fm = FileManager.default
        let baseName = L10n.tr("rc.new_file.default_name", language: language)
        let ext = template.fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))

        var candidate = directory.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while fm.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent("\(baseName) \(suffix).\(ext)")
            suffix += 1
        }

        do {
            if let custom = template.customTemplatePath, !custom.isEmpty, fm.fileExists(atPath: custom) {
                try fm.copyItem(at: URL(fileURLWithPath: custom), to: candidate)
            } else if let resourceName = template.builtInResourceName,
                      let bundled = Bundle.main.url(forResource: resourceName, withExtension: nil, subdirectory: "Templates") {
                try fm.copyItem(at: bundled, to: candidate)
            } else {
                try template.defaultContent.write(to: candidate, atomically: true, encoding: .utf8)
            }

            NSWorkspace.shared.activateFileViewerSelecting([candidate])
            if template.autoRename && AXIsProcessTrusted() {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(280))
                    self.triggerFinderRenameKeystroke()
                }
            }
        } catch {
            onToastMessage?(error.localizedDescription)
        }
    }

    private func triggerFinderRenameKeystroke() {
        let src = CGEventSource(stateID: .combinedSessionState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: true),
           let up = CGEvent(keyboardEventSource: src, virtualKey: 36, keyDown: false) {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
    }

    private func copyPaths(_ urls: [URL], fileNameOnly: Bool, language: AppLanguage) {
        guard !urls.isEmpty else { return }
        let text = urls.map { fileNameOnly ? $0.lastPathComponent : $0.path }.joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
        if !fileNameOnly {
            pb.writeObjects(urls as [NSURL])
        }
        onToastMessage?(L10n.tr("ocr.copied_badge", language: language, text.count))
    }

    private func directDelete(_ urls: [URL], skipConfirmation: Bool, language: AppLanguage) {
        guard !urls.isEmpty else { return }

        let performDelete = {
            let fm = FileManager.default
            for url in urls {
                try? fm.removeItem(at: url)
            }
        }

        if skipConfirmation {
            performDelete()
            return
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("rc.delete_confirm.title", language: language)
        let preview = urls.prefix(5).map(\.lastPathComponent).joined(separator: "\n")
        let extra = urls.count > 5 ? "\n…" : ""
        alert.informativeText = L10n.tr("rc.delete_confirm.message", language: language, urls.count, preview + extra)
        alert.addButton(withTitle: L10n.tr("rc.delete_confirm.ok", language: language))
        alert.addButton(withTitle: L10n.tr("rc.delete_confirm.cancel", language: language))
        if alert.runModal() == .alertFirstButtonReturn {
            performDelete()
        }
    }

    private func toggleHidden(_ urls: [URL]) {
        for var url in urls {
            do {
                let values = try url.resourceValues(forKeys: [.isHiddenKey])
                let currentlyHidden = values.isHidden ?? false
                var newValues = URLResourceValues()
                newValues.isHidden = !currentlyHidden
                try url.setResourceValues(newValues)
            } catch {
                continue
            }
        }
    }

    private func runShellAction(_ action: CustomShellAction, targets: [URL], directory: URL?) {
        let dirPath = directory?.path ?? FileManager.default.homeDirectoryForCurrentUser.path
        let targetPaths = targets.map(\.path)

        if action.runInTerminal {
            let escapedScript = action.script
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            let envPrefix = "export OCLIX_DIR=\(shellQuote(dirPath)); export OCLIX_TARGETS=\(shellQuote(targetPaths.joined(separator: "\n"))); "
            let appleScript = """
            tell application "Terminal"
                activate
                do script "\(envPrefix)\(escapedScript)"
            end tell
            """
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            proc.arguments = ["-e", appleScript]
            try? proc.run()
        } else {
            Task.detached {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/bin/zsh")
                proc.arguments = ["-lc", action.script]
                var env = ProcessInfo.processInfo.environment
                env["OCLIX_DIR"] = dirPath
                env["OCLIX_TARGETS"] = targetPaths.joined(separator: "\n")
                proc.environment = env
                proc.currentDirectoryURL = URL(fileURLWithPath: dirPath)
                try? proc.run()
                proc.waitUntilExit()
            }
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    private func parseShellArguments(_ raw: String) -> [String] {
        raw.split(separator: " ").map(String.init)
    }

    private func shellQuote(_ str: String) -> String {
        "'\(str.replacingOccurrences(of: "'", with: "'\\''"))'"
    }
}
