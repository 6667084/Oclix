import AppKit
import ApplicationServices
import Darwin
import Foundation
import OclixCore

@MainActor
public final class FinderActionExecutor {
    public var onOCRFileURLs: (([URL]) -> Void)?
    public var onTranslateFileURLs: (([URL]) -> Void)?
    public var onOpenSettings: (() -> Void)?
    public var onAuthorizeFolder: ((AuthorizedFolderEntry) -> Void)?
    public var onSwitchToFullDiskAccess: (() -> Void)?
    /// Parameters: `(message, isError)` so errors always display warning styling rather than green checkmarks.
    public var onToastMessage: ((String, Bool) -> Void)?

    private var isDeleteDialogActive = false
    private var isFolderAuthDialogActive = false

    public init() {}

    /// Executes an authenticated FinderSync action request after re-verifying all module and action policies on the host.
    @discardableResult
    public func execute(_ request: FinderActionRequest, settings: OclixSettings) -> (accepted: Bool, reason: String?) {
        // Always allow opening Settings even if the Right-Click module is currently toggled off
        if request.command == .openSettings {
            onOpenSettings?()
            return (true, nil)
        }

        guard settings.enableRightClickModule else {
            return (false, "Right-click module is disabled")
        }

        let urls = request.targetPaths.map { URL(fileURLWithPath: $0) }
        let directoryURL = request.directoryPath.map { URL(fileURLWithPath: $0) }
            ?? urls.first.map { isDirectory($0) ? $0 : $0.deletingLastPathComponent() }

        switch request.command {
        case .openWithApp:
            guard settings.rightClick.isSectionEnabled(.externalApps),
                  let appID = request.itemId,
                  let app = settings.rightClick.externalApps.first(where: { $0.id == appID && $0.isEnabled }) else {
                return (false, "App action disabled or not found")
            }
            open(targets: urls, directory: directoryURL, with: app, language: settings.language)
            return (true, nil)

        case .createNewFile:
            guard settings.rightClick.isSectionEnabled(.newFile),
                  let tplID = request.itemId,
                  let template = settings.rightClick.fileTemplates.first(where: { $0.id == tplID && $0.isEnabled }),
                  let dir = directoryURL else {
                return (false, "Template disabled or directory missing")
            }
            if requiresFolderAuthorizationPrompt(for: [dir], settings: settings) {
                let lang = settings.language
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.promptAndAuthorizeFolder(for: dir, language: lang) {
                        self.createNewFile(template: template, in: dir, language: lang)
                    }
                }
                return (true, nil)
            }
            createNewFile(template: template, in: dir, language: settings.language)
            return (true, nil)

        case .copyPath:
            guard isBuiltInEnabled(.copyPath, in: settings), request.isFromItemSelection, !urls.isEmpty else {
                return (false, "Action disabled or no items selected")
            }
            copyPaths(urls, fileNameOnly: false, language: settings.language)
            return (true, nil)

        case .copyFileName:
            guard isBuiltInEnabled(.copyFileName, in: settings), request.isFromItemSelection, !urls.isEmpty else {
                return (false, "Action disabled or no items selected")
            }
            copyPaths(urls, fileNameOnly: true, language: settings.language)
            return (true, nil)

        case .directDelete:
            guard isBuiltInEnabled(.directDelete, in: settings), request.isFromItemSelection, !urls.isEmpty else {
                return (false, "Delete action disabled or missing explicit item selection")
            }
            if let blocked = urls.first(where: { Self.isProtectedSystemPath($0) }) {
                onToastMessage?(L10n.tr("rc.delete_protected", language: settings.language, blocked.path), true)
                return (false, "Protected system or volume root path blocked")
            }
            // Dispatch modal confirmation on next main runloop turn so synchronous IPC ACK never blocks waiting for user click
            let lang = settings.language
            let parentDirs = uniqueParentDirectories(for: urls)
            let needsAuth = requiresFolderAuthorizationPrompt(for: parentDirs, settings: settings)
            Task { @MainActor [weak self] in
                guard let self else { return }
                if needsAuth {
                    for parentDir in parentDirs where !DiskFolderAuthorizationPolicy.isPathAuthorized(parentDir, entries: settings.authorizedFolders) {
                        guard self.promptAndAuthorizeFolder(for: parentDir, language: lang) else { return }
                    }
                }
                self.directDelete(urls, language: lang)
            }
            return (true, nil)

        case .toggleHidden:
            guard isBuiltInEnabled(.toggleHidden, in: settings), request.isFromItemSelection, !urls.isEmpty else {
                return (false, "Toggle hidden disabled or missing explicit item selection")
            }
            if let blocked = urls.first(where: { Self.isProtectedSystemPath($0) }) {
                onToastMessage?(L10n.tr("rc.delete_protected", language: settings.language, blocked.path), true)
                return (false, "Protected system or volume root path blocked")
            }
            let parentDirs = uniqueParentDirectories(for: urls)
            if requiresFolderAuthorizationPrompt(for: parentDirs, settings: settings) {
                let lang = settings.language
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    for parentDir in parentDirs where !DiskFolderAuthorizationPolicy.isPathAuthorized(parentDir, entries: settings.authorizedFolders) {
                        guard self.promptAndAuthorizeFolder(for: parentDir, language: lang) else { return }
                    }
                    self.toggleHidden(urls, language: lang)
                }
                return (true, nil)
            }
            toggleHidden(urls, language: settings.language)
            return (true, nil)

        case .openQuickFolder:
            guard settings.rightClick.isSectionEnabled(.quickFolders),
                  let folderID = request.itemId,
                  let folder = settings.rightClick.quickFolders.first(where: { $0.id == folderID && $0.isEnabled }) else {
                return (false, "Quick folder disabled or not found")
            }
            let targetURL = URL(fileURLWithPath: folder.path)
            guard FileManager.default.fileExists(atPath: targetURL.path), isDirectory(targetURL) else {
                onToastMessage?(L10n.tr("rc.folder_not_directory", language: settings.language, folder.path), true)
                return (false, "Quick folder target does not exist or is not a directory")
            }
            NSWorkspace.shared.open(targetURL)
            return (true, nil)

        case .airDrop:
            guard isBuiltInEnabled(.airDrop, in: settings), request.isFromItemSelection, !urls.isEmpty else {
                return (false, "AirDrop disabled or no items selected")
            }
            if let blocked = urls.first(where: { Self.isProtectedSystemPath($0) }) {
                onToastMessage?(L10n.tr("rc.delete_protected", language: settings.language, blocked.path), true)
                return (false, "Protected system or volume root path blocked")
            }
            if let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) {
                service.perform(withItems: urls)
                return (true, nil)
            } else {
                onToastMessage?(L10n.tr("rc.airdrop_unavailable", language: settings.language), true)
                return (false, "AirDrop service unavailable for selected items")
            }

        case .runCustomShell:
            guard settings.rightClick.isSectionEnabled(.customShell),
                  let shellID = request.itemId,
                  let action = settings.rightClick.customShellActions.first(where: { $0.id == shellID && $0.isEnabled }) else {
                return (false, "Shell action disabled or not found")
            }
            let effectiveDir: URL?
            if (action.contextScope == .foldersAndEmptySpace || action.contextScope == .foldersOnly),
               urls.count == 1,
               isDirectory(urls[0]) {
                effectiveDir = urls[0]
            } else {
                effectiveDir = directoryURL
            }
            let targetDir = effectiveDir ?? FileManager.default.homeDirectoryForCurrentUser
            if requiresFolderAuthorizationPrompt(for: [targetDir], settings: settings) {
                let lang = settings.language
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    if self.promptAndAuthorizeFolder(for: targetDir, language: lang) {
                        self.runShellAction(action, targets: urls, directory: targetDir)
                    }
                }
                return (true, nil)
            }
            runShellAction(action, targets: urls, directory: targetDir)
            return (true, nil)

        case .ocrFiles:
            guard settings.enableOCRModule, isBuiltInEnabled(.ocrImage, in: settings), !urls.isEmpty else {
                return (false, "OCR bridge disabled")
            }
            onOCRFileURLs?(urls)
            return (true, nil)

        case .translateFiles:
            guard settings.enableTranslationModule, isBuiltInEnabled(.translateImage, in: settings), !urls.isEmpty else {
                return (false, "Translate bridge disabled")
            }
            onTranslateFileURLs?(urls)
            return (true, nil)

        case .openSettings:
            onOpenSettings?()
            return (true, nil)
        }
    }

    private func isBuiltInEnabled(_ kind: BuiltInActionKind, in settings: OclixSettings) -> Bool {
        let requiredSection: RightClickSectionKind = (kind == .ocrImage || kind == .translateImage) ? .visualBridge : .builtInActions
        guard settings.rightClick.isSectionEnabled(requiredSection) else { return false }
        return settings.rightClick.builtInActions.first(where: { $0.kind == kind })?.isEnabled ?? false
    }

    // MARK: - Open With External App

    private func open(targets: [URL], directory: URL?, with app: ExternalAppItem, language: AppLanguage) {
        let appURL = URL(fileURLWithPath: app.appPath)
        guard FileManager.default.fileExists(atPath: appURL.path) else {
            onToastMessage?(L10n.tr("rc.app_not_found", language: language, app.name), true)
            return
        }
        // Verify target application bundle identity when bundleIdentifier is known
        if !app.bundleIdentifier.isEmpty,
           let actualBundleID = Bundle(url: appURL)?.bundleIdentifier,
           actualBundleID != app.bundleIdentifier {
            onToastMessage?(L10n.tr("rc.app_identity_mismatch", language: language, app.name), true)
            return
        }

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
                resolvedTargets = [isRegularDirectory(first) ? first : first.deletingLastPathComponent()]
            } else if let dir = directory {
                resolvedTargets = [dir]
            }
        } else if resolvedTargets.isEmpty, let dir = directory {
            resolvedTargets = [dir]
        }

        let config = NSWorkspace.OpenConfiguration()
        do {
            let parsedArgs = try app.resolvedArguments()
            if !parsedArgs.isEmpty {
                config.arguments = parsedArgs
            }
        } catch {
            onToastMessage?(error.localizedDescription, true)
            return
        }
        if !app.environmentVariables.isEmpty {
            config.environment = app.environmentVariables
        }
        config.activates = true

        // Use Swift async/await overloads instead of Objective-C completion-handler closures:
        // LaunchServices invokes completion blocks on background dispatch queues, which triggers
        // Swift 6's MainActor executor assertion (`_dispatch_assert_queue_fail` / SIGTRAP) if a
        // closure is formed inside a `@MainActor` method.
        let targetsToOpen = resolvedTargets
        let appName = app.name
        Task { @MainActor [weak self] in
            do {
                if targetsToOpen.isEmpty {
                    _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
                } else {
                    _ = try await NSWorkspace.shared.open(targetsToOpen, withApplicationAt: appURL, configuration: config)
                }
            } catch {
                self?.onToastMessage?(L10n.tr("rc.app_open_failed", language: language, appName, error.localizedDescription), true)
            }
        }
    }

    // MARK: - Specific Folders Authorization Prompt

    private func uniqueParentDirectories(for urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let parent = url.standardizedFileURL.deletingLastPathComponent()
            if seen.insert(parent.path).inserted {
                result.append(parent)
            }
        }
        return result
    }

    private func requiresFolderAuthorizationPrompt(for directories: [URL], settings: OclixSettings) -> Bool {
        guard settings.diskAccessMode == .specificFolders else { return false }
        return directories.contains { !DiskFolderAuthorizationPolicy.isPathAuthorized($0, entries: settings.authorizedFolders) }
    }

    /// Asks the user to authorize `directory` when operating in Specific Folders mode,
    /// using `NSOpenPanel` pre-navigated to `directory` so macOS TCC Files & Folders also records consent.
    private func promptAndAuthorizeFolder(for directory: URL, language: AppLanguage) -> Bool {
        guard !isFolderAuthDialogActive else { return false }
        isFolderAuthDialogActive = true
        defer { isFolderAuthDialogActive = false }

        let targetDir = directory.standardizedFileURL
        NSApp.activate(ignoringOtherApps: true)

        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = L10n.tr("rc.folder_auth.title", language: language)
        alert.informativeText = L10n.tr("rc.folder_auth.message", language: language, targetDir.path)
        alert.addButton(withTitle: L10n.tr("rc.folder_auth.authorize", language: language))
        alert.addButton(withTitle: L10n.tr("rc.folder_auth.switch_full", language: language))
        alert.addButton(withTitle: L10n.tr("common.cancel", language: language))

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            onSwitchToFullDiskAccess?()
            return false
        }
        guard response == .alertFirstButtonReturn else {
            return false
        }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = targetDir
        panel.prompt = L10n.tr("perm.disk_mode.panel_prompt", language: language)
        panel.message = L10n.tr("rc.folder_auth.panel_message", language: language, targetDir.lastPathComponent)

        guard panel.runModal() == .OK, let chosenURL = panel.url else {
            return false
        }

        let bookmark = try? chosenURL.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        let entry = AuthorizedFolderEntry(
            path: chosenURL.standardizedFileURL.path,
            displayName: chosenURL.lastPathComponent,
            bookmarkData: bookmark
        )
        onAuthorizeFolder?(entry)

        if DiskFolderAuthorizationPolicy.isURL(targetDir, insideAuthorizedPath: entry.path) {
            onToastMessage?(L10n.tr("rc.folder_auth.granted_toast", language: language, entry.displayName), false)
            return true
        } else {
            onToastMessage?(L10n.tr("rc.folder_auth.wrong_folder", language: language), true)
            return false
        }
    }

    // MARK: - Exclusive New File Creation (No Overwrite Race)

    private func createNewFile(template: FileTemplateItem, in directory: URL, language: AppLanguage) {
        let fm = FileManager.default
        let baseName = L10n.tr("rc.new_file.default_name", language: language)
        let ext = template.fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))

        // Resolve template source before touching destination directory
        enum SourceMode {
            case copyFile(URL)
            case textContent(Data)
        }

        let sourceMode: SourceMode
        if let custom = template.customTemplatePath, !custom.isEmpty {
            guard fm.fileExists(atPath: custom) else {
                onToastMessage?(L10n.tr("rc.template_missing", language: language, custom), true)
                return
            }
            sourceMode = .copyFile(URL(fileURLWithPath: custom))
        } else if let resourceName = template.builtInResourceName, !resourceName.isEmpty {
            guard let bundled = Bundle.main.url(forResource: resourceName, withExtension: nil, subdirectory: "Templates") else {
                onToastMessage?(L10n.tr("rc.template_missing", language: language, resourceName), true)
                return
            }
            sourceMode = .copyFile(bundled)
        } else {
            sourceMode = .textContent(Data(template.defaultContent.utf8))
        }

        var createdURL: URL?
        for attempt in 1...500 {
            let fileName = attempt == 1 ? "\(baseName).\(ext)" : "\(baseName) \(attempt).\(ext)"
            let candidate = directory.appendingPathComponent(fileName)

            switch sourceMode {
            case .textContent(let data):
                // Exclusive atomic creation via O_CREAT | O_EXCL prevents concurrent overwrites
                let fd = Darwin.open(candidate.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o644)
                if fd >= 0 {
                    defer { Darwin.close(fd) }
                    let written: Bool = data.withUnsafeBytes { raw in
                        guard !data.isEmpty, let ptr = raw.baseAddress else { return true }
                        var total = 0
                        while total < data.count {
                            let n = Darwin.write(fd, ptr.advanced(by: total), data.count - total)
                            if n < 0 { return false }
                            total += n
                        }
                        return true
                    }
                    if written {
                        createdURL = candidate
                        break
                    } else {
                        try? fm.removeItem(at: candidate)
                        onToastMessage?(L10n.tr("common.save_failed", language: language, String(cString: strerror(errno))), true)
                        return
                    }
                } else if errno == EEXIST {
                    continue
                } else {
                    let errCode = errno
                    if errCode == EPERM || errCode == EACCES {
                        onToastMessage?(L10n.tr("rc.disk_permission_denied", language: language), true)
                    } else {
                        onToastMessage?(L10n.tr("common.save_failed", language: language, String(cString: strerror(errCode))), true)
                    }
                    return
                }

            case .copyFile(let srcURL):
                do {
                    try fm.copyItem(at: srcURL, to: candidate)
                    createdURL = candidate
                    break
                } catch let nsErr as NSError where nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileWriteFileExistsError {
                    continue
                } catch let nsErr as NSError where Self.isPermissionDeniedError(nsErr) {
                    onToastMessage?(L10n.tr("rc.disk_permission_denied", language: language), true)
                    return
                } catch {
                    onToastMessage?(L10n.tr("common.save_failed", language: language, error.localizedDescription), true)
                    return
                }
            }
            if createdURL != nil { break }
        }

        guard let finalURL = createdURL else {
            onToastMessage?(L10n.tr("common.save_failed", language: language, "Too many identically named files (>500)"), true)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([finalURL])
        if template.autoRename && AXIsProcessTrusted() {
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(300))
                // Verify Finder is actually frontmost before posting Return keystroke
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.finder" else {
                    return
                }
                self.triggerFinderRenameKeystroke()
            }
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

    // MARK: - Copy Paths (Plain Text Only)

    private func copyPaths(_ urls: [URL], fileNameOnly: Bool, language: AppLanguage) {
        guard !urls.isEmpty else { return }
        let text = urls
            .map { url in
                let std = url.standardizedFileURL
                return fileNameOnly ? std.lastPathComponent : std.path
            }
            .joined(separator: "\n")
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.setString(text, forType: .string)
        if ok {
            onToastMessage?(L10n.tr("rc.paths_copied", language: language, urls.count), false)
        } else {
            onToastMessage?(L10n.tr("ocr.copy_failed", language: language), true)
        }
    }

    // MARK: - Protected Permanent Delete (Always Confirmed on Host)

    public nonisolated static func isProtectedSystemPath(_ url: URL) -> Bool {
        ProtectedPathPolicy.isProtectedSystemPath(url)
    }

    private struct FileIdentitySnapshot: Sendable {
        let url: URL
        let dev: dev_t
        let ino: ino_t
        let isSymlink: Bool
        let parentDev: dev_t
        let parentIno: ino_t
    }

    private nonisolated static func captureFileIdentity(for url: URL) -> FileIdentitySnapshot? {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return nil }
        var parentSt = stat()
        let parentPath = url.deletingLastPathComponent().path
        // Follow symlinks on the parent directory (e.g. /tmp -> /private/tmp) to match open(O_DIRECTORY) in quarantineAndRemoveVerified;
        // the target itself remains strictly lstat/AT_SYMLINK_NOFOLLOW.
        guard stat(parentPath, &parentSt) == 0 else { return nil }
        let isSym = (st.st_mode & S_IFMT) == S_IFLNK
        return FileIdentitySnapshot(
            url: url,
            dev: st.st_dev,
            ino: st.st_ino,
            isSymlink: isSym,
            parentDev: parentSt.st_dev,
            parentIno: parentSt.st_ino
        )
    }

    private func directDelete(_ urls: [URL], language: AppLanguage) {
        guard !urls.isEmpty else { return }
        guard !isDeleteDialogActive else { return }
        isDeleteDialogActive = true
        defer { isDeleteDialogActive = false }

        // Block any protected system/home/volume-root path before showing dialog
        if let blocked = urls.first(where: { Self.isProtectedSystemPath($0) }) {
            onToastMessage?(L10n.tr("rc.delete_protected", language: language, blocked.path), true)
            return
        }

        // Capture exact filesystem identity (device, inode, symlink bit, parent inode) BEFORE asking confirmation
        var snapshots: [FileIdentitySnapshot] = []
        for url in urls {
            guard let snap = Self.captureFileIdentity(for: url) else {
                onToastMessage?(L10n.tr("rc.delete_partial_failed", language: language, 1, url.lastPathComponent), true)
                return
            }
            snapshots.append(snap)
        }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = L10n.tr("rc.delete_confirm.title", language: language)

        if urls.count <= 6 {
            let preview = urls.map(\.path).joined(separator: "\n")
            alert.informativeText = L10n.tr("rc.delete_confirm.message", language: language, urls.count, preview)
        } else {
            alert.informativeText = L10n.tr("rc.delete_all_targets_label", language: language, urls.count)
            let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 420, height: 150))
            scroll.hasVerticalScroller = true
            scroll.borderType = .bezelBorder
            let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 150))
            textView.isEditable = false
            textView.isSelectable = true
            textView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.string = urls.map(\.path).joined(separator: "\n")
            scroll.documentView = textView
            alert.accessoryView = scroll
        }

        // Make Cancel the first (default Return) button so accidental Enter never deletes files
        alert.addButton(withTitle: L10n.tr("rc.delete_confirm.cancel", language: language))
        let deleteBtn = alert.addButton(withTitle: L10n.tr("rc.delete_confirm.ok", language: language))
        deleteBtn.hasDestructiveAction = true

        guard alert.runModal() == .alertSecondButtonReturn else { return }

        // Execute recursive descriptor-pinned deletion OFF the main thread so large directories (e.g. node_modules)
        // never freeze UI rendering or starve IPC!
        let confirmedSnapshots = snapshots
        Task.detached(priority: .userInitiated) { [weak self] in
            var failedItems: [String] = []
            var changedItems: [String] = []

            for snap in confirmedSnapshots {
                switch Self.quarantineAndRemoveVerified(snapshot: snap) {
                case .deleted:
                    break
                case .identityChanged:
                    changedItems.append(snap.url.lastPathComponent)
                case .failed(let errMsg):
                    failedItems.append("\(snap.url.lastPathComponent) (\(errMsg))")
                }
            }

            await MainActor.run { [weak self] in
                guard let self else { return }
                if !changedItems.isEmpty {
                    self.onToastMessage?(L10n.tr("rc.delete_target_changed", language: language, changedItems.prefix(3).joined(separator: ", ")), true)
                } else if !failedItems.isEmpty {
                    self.onToastMessage?(L10n.tr("rc.delete_partial_failed", language: language, failedItems.count, failedItems.prefix(3).joined(separator: "; ")), true)
                }
            }
        }
    }

    private enum VerifiedDeleteOutcome: Sendable {
        case deleted
        case identityChanged
        case failed(String)
    }

    /// Eliminates path-level TOCTOU between final `lstat` and deletion by pinning the parent directory descriptor,
    /// atomically `renameat`-ing the target into a private `0700` same-volume quarantine directory, re-verifying
    /// `(st_dev, st_ino, isSymlink)` on the isolated object via `fstatat`, restoring untouched if replaced, and
    /// unlinking only the verified object inside quarantine.
    private nonisolated static func quarantineAndRemoveVerified(snapshot snap: FileIdentitySnapshot) -> VerifiedDeleteOutcome {
        guard !isProtectedSystemPath(snap.url) else {
            return .identityChanged
        }

        let parentURL = snap.url.deletingLastPathComponent()
        let childName = snap.url.lastPathComponent
        guard !childName.isEmpty, childName != ".", childName != ".." else {
            return .identityChanged
        }

        let parentFD = Darwin.open(parentURL.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard parentFD >= 0 else {
            return .failed(String(cString: strerror(errno)))
        }
        defer { Darwin.close(parentFD) }

        var parentSt = stat()
        guard fstat(parentFD, &parentSt) == 0,
              parentSt.st_dev == snap.parentDev,
              parentSt.st_ino == snap.parentIno else {
            return .identityChanged
        }

        // Pre-check identity via pinned parentFD before isolating
        var preSt = stat()
        guard fstatat(parentFD, childName, &preSt, AT_SYMLINK_NOFOLLOW) == 0,
              preSt.st_dev == snap.dev,
              preSt.st_ino == snap.ino,
              ((preSt.st_mode & S_IFMT) == S_IFLNK) == snap.isSymlink else {
            return .identityChanged
        }

        // Create private 0700 quarantine dir inside the pinned parent dir on the exact same volume
        let quarantineName = ".oclix-del-\(UUID().uuidString.prefix(12))"
        guard mkdirat(parentFD, quarantineName, 0o700) == 0 else {
            return .failed(String(cString: strerror(errno)))
        }
        defer {
            _ = unlinkat(parentFD, quarantineName, AT_REMOVEDIR)
        }

        let qFD = openat(parentFD, quarantineName, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard qFD >= 0 else {
            return .failed(String(cString: strerror(errno)))
        }
        defer { Darwin.close(qFD) }

        // Verify newly opened quarantine directory is owned by us, strictly 0700, on the same volume
        var qSt = stat()
        guard fstat(qFD, &qSt) == 0,
              qSt.st_dev == parentSt.st_dev,
              qSt.st_uid == getuid(),
              (qSt.st_mode & 0o777) == 0o700 else {
            return .failed("Quarantine directory verification failed")
        }

        let isolatedName = "target"
        // Use RENAME_EXCL so quarantine move can NEVER overwrite an existing entry inside qFD
        guard renameatx_np(parentFD, childName, qFD, isolatedName, UInt32(RENAME_EXCL)) == 0 else {
            return .failed(String(cString: strerror(errno)))
        }

        // Post-isolation identity check inside private 0700 quarantine directory!
        var postSt = stat()
        guard fstatat(qFD, isolatedName, &postSt, AT_SYMLINK_NOFOLLOW) == 0,
              postSt.st_dev == snap.dev,
              postSt.st_ino == snap.ino,
              ((postSt.st_mode & S_IFMT) == S_IFLNK) == snap.isSymlink else {
            // Non-overwriting restore (`RENAME_EXCL`): never clobber a newer entry occupying `childName`!
            if renameatx_np(qFD, isolatedName, parentFD, childName, UInt32(RENAME_EXCL)) != 0 {
                // Leave quarantined object intact and report exact quarantine folder path
                return .failed("Object changed during confirmation and name was reused; preserved at \(parentURL.appendingPathComponent(quarantineName).path)")
            }
            return .identityChanged
        }

        let isDir = (postSt.st_mode & S_IFMT) == S_IFDIR
        if !isDir {
            guard unlinkat(qFD, isolatedName, 0) == 0 else {
                let err = String(cString: strerror(errno))
                _ = renameatx_np(qFD, isolatedName, parentFD, childName, UInt32(RENAME_EXCL))
                return .failed(err)
            }
            return .deleted
        } else {
            // Pure descriptor-relative recursive removal (ZERO path re-resolution after quarantine!)
            if let errMsg = removeDirectoryRecursively(parentFD: qFD, name: isolatedName) {
                return .failed("\(errMsg) (remaining contents preserved in \(parentURL.appendingPathComponent(quarantineName).path))")
            }
            return .deleted
        }
    }

    /// Descriptor-pinned recursive directory remover using `openat(O_NOFOLLOW)` + `fdopendir` + `unlinkat`.
    private nonisolated static func removeDirectoryRecursively(parentFD: Int32, name: String) -> String? {
        let dirFD = openat(parentFD, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard dirFD >= 0 else {
            return String(cString: strerror(errno))
        }
        guard let dirStream = fdopendir(dirFD) else {
            let err = String(cString: strerror(errno))
            Darwin.close(dirFD)
            return err
        }
        defer { closedir(dirStream) } // closes dirFD as well

        var childNames: [String] = []
        while let entryPtr = readdir(dirStream) {
            let childName = withUnsafePointer(to: &entryPtr.pointee.d_name) { ptr in
                ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) {
                    String(cString: $0)
                }
            }
            if childName == "." || childName == ".." { continue }
            childNames.append(childName)
        }

        for child in childNames {
            var st = stat()
            guard fstatat(dirFD, child, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                return String(cString: strerror(errno))
            }
            if (st.st_mode & S_IFMT) == S_IFDIR {
                if let subErr = removeDirectoryRecursively(parentFD: dirFD, name: child) {
                    return subErr
                }
            } else {
                if unlinkat(dirFD, child, 0) != 0 {
                    return String(cString: strerror(errno))
                }
            }
        }

        if unlinkat(parentFD, name, AT_REMOVEDIR) != 0 {
            return String(cString: strerror(errno))
        }
        return nil
    }

    private func toggleHidden(_ urls: [URL], language: AppLanguage) {
        var failures: [String] = []
        var sawPermissionDenied = false
        for var url in urls {
            do {
                let values = try url.resourceValues(forKeys: [.isHiddenKey])
                let currentlyHidden = values.isHidden ?? false
                var newValues = URLResourceValues()
                newValues.isHidden = !currentlyHidden
                try url.setResourceValues(newValues)
            } catch let nsErr as NSError {
                if Self.isPermissionDeniedError(nsErr) {
                    sawPermissionDenied = true
                }
                failures.append(url.lastPathComponent)
            }
        }
        if !failures.isEmpty {
            if sawPermissionDenied {
                onToastMessage?(L10n.tr("rc.disk_permission_denied", language: language), true)
            } else {
                onToastMessage?(L10n.tr("common.save_failed", language: language, failures.joined(separator: ", ")), true)
            }
        }
    }

    // MARK: - Injection-Safe Custom Shell Execution

    /// Encodes `OCLIX_DIR`, `OCLIX_TARGETS`, and the user's script using base64 inside a single-line POSIX command
    /// so arbitrary quotes, backslashes, or literal newlines in file/directory names can NEVER escape AppleScript or split Terminal lines.
    public static func buildSafeTerminalPayload(script: String, dirPath: String, targetPaths: [String]) -> String {
        let dirB64 = Data(dirPath.utf8).base64EncodedString()
        let targetsB64 = Data(targetPaths.joined(separator: "\n").utf8).base64EncodedString()
        let scriptB64 = Data(script.utf8).base64EncodedString()
        return """
        OCLIX_DIR="$(printf %s '\(dirB64)' | /usr/bin/base64 -D)" \
        OCLIX_TARGETS="$(printf %s '\(targetsB64)' | /usr/bin/base64 -D)" \
        /bin/zsh -lc "$(printf %s '\(scriptB64)' | /usr/bin/base64 -D)"
        """
    }

    private func runShellAction(_ action: CustomShellAction, targets: [URL], directory: URL?) {
        let dirPath = directory?.path ?? FileManager.default.homeDirectoryForCurrentUser.path
        let targetPaths = targets.map(\.path)

        if action.runInTerminal {
            // Fixed AppleScript source taking payload strictly via `on run argv` — zero string interpolation into AppleScript!
            let safeCommand = Self.buildSafeTerminalPayload(script: action.script, dirPath: dirPath, targetPaths: targetPaths)
            let fixedAppleScript = """
            on run argv
                tell application "Terminal"
                    activate
                    do script (item 1 of argv)
                end tell
            end run
            """
            Task.detached { [weak self] in
                do {
                    let res = try ProcessRunner.run(
                        executablePath: "/usr/bin/osascript",
                        arguments: ["-e", fixedAppleScript, "--", safeCommand],
                        timeoutSeconds: 20
                    )
                    if res.terminationStatus != 0 {
                        let msg = res.stderrString.isEmpty ? "Terminal launch failed" : res.stderrString
                        await MainActor.run { [weak self] in
                            self?.onToastMessage?(msg, true)
                        }
                    }
                } catch {
                    let msg = error.localizedDescription
                    await MainActor.run { [weak self] in
                        self?.onToastMessage?(msg, true)
                    }
                }
            }
        } else {
            Task.detached { [weak self] in
                var env = ProcessInfo.processInfo.environment
                env["OCLIX_DIR"] = dirPath
                env["OCLIX_TARGETS"] = targetPaths.joined(separator: "\n")
                do {
                    let res = try ProcessRunner.run(
                        executablePath: "/bin/zsh",
                        arguments: ["-lc", action.script],
                        environment: env,
                        currentDirectoryURL: URL(fileURLWithPath: dirPath),
                        timeoutSeconds: 60
                    )
                    if res.terminationStatus != 0 {
                        let msg = res.stderrString.isEmpty ? "Shell exit code \(res.terminationStatus)" : res.stderrString
                        await MainActor.run { [weak self] in
                            self?.onToastMessage?(msg, true)
                        }
                    }
                } catch {
                    let msg = error.localizedDescription
                    await MainActor.run { [weak self] in
                        self?.onToastMessage?(msg, true)
                    }
                }
            }
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    private func isRegularDirectory(_ url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
            return (values.isDirectory == true) && (values.isPackage != true)
        }
        return isDirectory(url) && !NSWorkspace.shared.isFilePackage(atPath: url.path)
    }

    private static func isPermissionDeniedError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain,
           error.code == NSFileWriteNoPermissionError || error.code == NSFileReadNoPermissionError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain,
           error.code == Int(EPERM) || error.code == Int(EACCES) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionDeniedError(underlying)
        }
        return false
    }
}
