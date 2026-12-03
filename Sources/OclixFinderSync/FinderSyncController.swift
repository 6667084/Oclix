import AppKit
import FinderSync
import Foundation
import OclixCore
import OSLog

@objc(OclixFinderSync)
final class OclixFinderSync: FIFinderSync, @unchecked Sendable {
    private static let logger = Logger(subsystem: "io.github.6667084.oclix", category: "FinderSync")
    private let configStore = SharedConfigStore()
    private let ipcClient: OclixIPCClient
    private let snapshotQueue = DispatchQueue(label: "io.github.6667084.oclix.findersync.snapshot", qos: .userInitiated)
    private let actionQueue = DispatchQueue(label: "io.github.6667084.oclix.findersync.action", qos: .userInitiated)
    private let stateLock = NSLock()

    private var snapshot: FinderMenuSnapshot
    private var hasAuthenticatedSnapshot: Bool
    private var hasEverAuthenticatedInProcess = false
    private var lastSnapshotFetchAt: Date = .distantPast
    private var snapshotFetchInFlight = false
    private var iconCache: [String: NSImage] = [:]
    private let maxIconCacheEntries = 64
    // FinderSync XPC strips `NSMenuItem.representedObject` when bridging menus to Finder.app,
    // while preserving integer `NSMenuItem.tag`. Map monotonic non-zero tags to frozen action payloads.
    private var nextActionTag: Int = 1
    private var actionPayloadsByTag: [Int: MenuActionPayload] = [:]
    private var actionTagOrder: [Int] = []
    private let maxActionPayloads = 512
    private var workspaceObservers: [NSObjectProtocol] = []
    private var dncObservers: [NSObjectProtocol] = []

    private static let visualExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif"
    ]

    override init() {
        // Inside App Sandbox, NSHomeDirectory() points directly to this extension's own container Data dir.
        let containerSocket = (NSHomeDirectory() as NSString).appendingPathComponent("s")
        self.ipcClient = OclixIPCClient(socketPath: containerSocket)
        if let cached = configStore.loadCachedFinderSnapshot() {
            self.snapshot = cached
            self.hasAuthenticatedSnapshot = true
        } else {
            self.snapshot = FinderMenuSnapshot.failClosedDefault()
            self.hasAuthenticatedSnapshot = false
        }
        super.init()

        refreshMonitoredDirectories()
        observeVolumeMounts()
        observeSnapshotPings()
        pullSnapshotAsync(force: true)
    }

    deinit {
        let wsNC = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsNC.removeObserver(token)
        }
        let dnc = DistributedNotificationCenter.default()
        for token in dncObservers {
            dnc.removeObserver(token)
        }
    }

    // MARK: - Directory Observation (Covers root, iCloud Drive & external mounted volumes safely)

    private func refreshMonitoredDirectories() {
        var dirs: Set<URL> = [URL(fileURLWithPath: "/")]
        if let mounted = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil,
            options: [.skipHiddenVolumes]
        ) {
            for vol in mounted {
                dirs.insert(vol)
            }
        }
        FIFinderSyncController.default().directoryURLs = dirs
    }

    private func observeVolumeMounts() {
        let nc = NSWorkspace.shared.notificationCenter
        let mountToken = nc.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshMonitoredDirectories()
        }
        let unmountToken = nc.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshMonitoredDirectories()
        }
        workspaceObservers = [mountToken, unmountToken]
    }

    /// Listens only to payload-less wake pings from the host app and fetches the minimal menu snapshot
    /// directly over the kernel-authenticated Unix socket.
    private func observeSnapshotPings() {
        let dnc = DistributedNotificationCenter.default()
        let token = dnc.addObserver(
            forName: OclixIPC.snapshotChangedPingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.pullSnapshotAsync(force: true)
        }
        dncObservers = [token]
    }

    private func pullSnapshotAsync(force: Bool = false) {
        let now = Date()
        stateLock.lock()
        if snapshotFetchInFlight {
            stateLock.unlock()
            return
        }
        if !force && hasAuthenticatedSnapshot && now.timeIntervalSince(lastSnapshotFetchAt) < 60.0 {
            stateLock.unlock()
            return
        }
        snapshotFetchInFlight = true
        stateLock.unlock()

        snapshotQueue.async { [weak self] in
            guard let self else { return }
            defer {
                self.stateLock.lock()
                self.snapshotFetchInFlight = false
                self.stateLock.unlock()
            }
            let detailed = self.ipcClient.fetchSnapshotDetailed()
            if detailed.unauthorized {
                self.handleUnauthorizedResponse()
                return
            }
            guard let fresh = detailed.snapshot else { return }
            self.applyFreshSnapshot(fresh)
        }
    }

    private func handleUnauthorizedResponse() {
        stateLock.lock()
        let shouldRespawn = hasEverAuthenticatedInProcess || hasAuthenticatedSnapshot
        stateLock.unlock()
        Self.logger.warning("IPC returned unauthorized (shouldRespawn=\(shouldRespawn, privacy: .public))")
        if shouldRespawn {
            // Host app was atomically upgraded while this older extension process remained alive;
            // exit cleanly so macOS pkd/Finder respawns the updated embedded .appex.
            Darwin.exit(0)
        }
    }

    private func applyFreshSnapshot(_ fresh: FinderMenuSnapshot) {
        stateLock.lock()
        let changed = !Self.snapshotContentEquals(self.snapshot, fresh) || !self.hasAuthenticatedSnapshot
        self.lastSnapshotFetchAt = Date()
        self.hasEverAuthenticatedInProcess = true
        if changed {
            let validPaths = Set(fresh.externalApps.map(\.appPath))
            self.iconCache = self.iconCache.filter { validPaths.contains($0.key) }
            self.snapshot = fresh
            self.hasAuthenticatedSnapshot = true
        }
        stateLock.unlock()

        if changed {
            snapshotQueue.async { [weak self] in
                self?.configStore.cacheFinderSnapshotInDefaults(fresh)
            }
        }
    }

    private static func snapshotContentEquals(_ a: FinderMenuSnapshot, _ b: FinderMenuSnapshot) -> Bool {
        a.isEnabled == b.isEnabled
            && a.language == b.language
            && a.iconStyle == b.iconStyle
            && a.sectionOrder == b.sectionOrder
            && a.disabledSections == b.disabledSections
            && a.enableOCRBridge == b.enableOCRBridge
            && a.enableTranslateBridge == b.enableTranslateBridge
            && a.externalApps == b.externalApps
            && a.builtInActions == b.builtInActions
            && a.newFilePlacement == b.newFilePlacement
            && a.fileTemplates == b.fileTemplates
            && a.quickFoldersPlacement == b.quickFoldersPlacement
            && a.quickFoldersScope == b.quickFoldersScope
            && a.quickFolders == b.quickFolders
            && a.customShellPlacement == b.customShellPlacement
            && a.customShellActions == b.customShellActions
    }

    private func currentSnapshotState() -> (snapshot: FinderMenuSnapshot, hasAuthenticated: Bool) {
        stateLock.lock()
        defer { stateLock.unlock() }
        return (snapshot, hasAuthenticatedSnapshot)
    }

    // MARK: - Context Menu Rendering

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        // Throttled refresh: only polls if unauthenticated or stale (>60s); live edits arrive via DistributedNotificationCenter.
        var (snap, hasAuth) = currentSnapshotState()
        if !hasAuth {
            // Cold-start fast path: bounded <= 120ms wall-clock budget (typically ~1-3ms when host is running,
            // <1ms when socket is absent) so the first right-click renders the full menu without stalling Finder.
            let fast = ipcClient.fetchSnapshotDetailed(timeoutMilliseconds: 120)
            if fast.unauthorized {
                handleUnauthorizedResponse()
            } else if let fresh = fast.snapshot {
                applyFreshSnapshot(fresh)
                (snap, hasAuth) = currentSnapshotState()
            } else {
                pullSnapshotAsync(force: true)
            }
        } else {
            pullSnapshotAsync(force: false)
        }
        if !hasAuth {
            // Cold-start safe entry: before the first authenticated snapshot arrives, expose ONLY a single safe
            // "Launch Oclix" menu item so the user can wake Oclix directly from Finder without destructive actions.
            let menu = NSMenu(title: "Oclix")
            menu.addItem(makeActionItem(
                title: L10n.tr("rc.launch_oclix", language: .system),
                symbol: "eye.circle",
                command: .openSettings,
                targetPaths: [],
                directoryPath: nil,
                isFromItemSelection: false,
                iconStyle: .monochrome
            ))
            return menu
        }
        guard snap.isEnabled else { return nil }

        let isItemMenu: Bool
        switch menuKind {
        case .contextualMenuForItems:
            isItemMenu = true
        case .contextualMenuForContainer, .contextualMenuForSidebar, .toolbarItemMenu:
            isItemMenu = false
        @unknown default:
            return nil
        }

        let controller = FIFinderSyncController.default()
        let selectedURLs = controller.selectedItemURLs() ?? []
        let targetedURL = controller.targetedURL()

        // Item-destructive and item-specific actions ONLY operate on explicitly selected items in an item context menu,
        // NEVER falling back to the containing directory when right-clicking empty folder space.
        let explicitItems: [URL] = isItemMenu ? selectedURLs : []
        let hasExplicitItems = !explicitItems.isEmpty
        let containerTargets: [URL]
        if isItemMenu && !explicitItems.isEmpty {
            containerTargets = explicitItems
        } else if let targeted = targetedURL {
            containerTargets = [targeted]
        } else {
            containerTargets = selectedURLs
        }

        // Resolve working directory reliably even when Finder reports nil `targetedURL` (e.g. Desktop/expanded subfolders).
        let directoryURL: URL?
        if isItemMenu {
            if let targeted = targetedURL {
                directoryURL = targeted
            } else if let first = explicitItems.first {
                directoryURL = first.deletingLastPathComponent()
            } else {
                directoryURL = nil
            }
        } else {
            directoryURL = targetedURL ?? selectedURLs.first.map { Self.isRegularDirectory($0) ? $0 : $0.deletingLastPathComponent() }
        }
        let directoryPath = directoryURL?.path

        // Classify selected items: pure folders vs pure files vs mixed (packages like .app count as files)
        let isSidebarMenu = (menuKind == .contextualMenuForSidebar)
        let isContainerEmptySpaceMenu = (!hasExplicitItems && (menuKind == .contextualMenuForContainer || menuKind == .toolbarItemMenu))
        let folderCount = explicitItems.filter { Self.isRegularDirectory($0) }.count
        let allSelectedAreFolders = hasExplicitItems && folderCount == explicitItems.count
        let allSelectedAreFiles = hasExplicitItems && folderCount == 0
        let hasProtectedSelection = hasExplicitItems && explicitItems.contains { ProtectedPathPolicy.isProtectedSystemPath($0) }

        let lang = snap.language
        // Visual targets must be real image files (never a directory whose name happens to end with ".png")
        let visualItems = hasExplicitItems
            ? explicitItems.filter { !Self.isRegularDirectory($0) && Self.visualExtensions.contains($0.pathExtension.lowercased()) }
            : []
        let hasVisualTargets = !visualItems.isEmpty

        let topMenu = NSMenu(title: "Oclix")
        let subMenu = NSMenu(title: L10n.tr("rc.submenu_title", language: lang))

        func addItem(_ item: NSMenuItem, placement: MenuPlacement) {
            if placement == .topLevel && menuKind != .toolbarItemMenu {
                topMenu.addItem(item)
            } else {
                subMenu.addItem(item)
            }
        }

        let openTargetPaths = containerTargets.map(\.path)
        let explicitPaths = explicitItems.map(\.path)
        let disabledSectionSet = Set(snap.disabledSections)

        for section in RightClickSectionKind.normalize(snap.sectionOrder) where !disabledSectionSet.contains(section) {
            switch section {
            case .visualBridge:
                // Visual OCR & Translate bridge items (explicitly selected image files only)
                if hasVisualTargets {
                    let visualPaths = visualItems.map(\.path)

                    for cfg in snap.builtInActions where cfg.isEnabled {
                        if cfg.kind == .ocrImage && snap.enableOCRBridge {
                            addItem(makeActionItem(
                                title: cfg.resolvedDisplayTitle(language: lang),
                                symbol: "text.viewfinder",
                                command: .ocrFiles,
                                targetPaths: visualPaths,
                                directoryPath: directoryPath,
                                isFromItemSelection: true,
                                iconStyle: snap.iconStyle
                            ), placement: cfg.placement)
                        } else if cfg.kind == .translateImage && snap.enableTranslateBridge {
                            addItem(makeActionItem(
                                title: cfg.resolvedDisplayTitle(language: lang),
                                symbol: "translate",
                                command: .translateFiles,
                                targetPaths: visualPaths,
                                directoryPath: directoryPath,
                                isFromItemSelection: true,
                                iconStyle: snap.iconStyle
                            ), placement: cfg.placement)
                        }
                    }
                }

            case .externalApps:
                // External Apps (Open With) in user-defined order with strict context matching:
                // - Empty folder background / sidebar / pure folder selection: requires `showsInFolderContext`
                // - Pure file selection: requires `showsInFileContext`
                // - Mixed selection (both files & folders): requires BOTH capabilities so file-only apps never receive folders
                let isPureFolderContext = !hasExplicitItems || allSelectedAreFolders
                let isMixedFileAndFolderContext = hasExplicitItems && !allSelectedAreFolders && !allSelectedAreFiles
                for app in snap.externalApps {
                    if isSidebarMenu {
                        guard app.showsInFolderContext, directoryPath != nil else { continue }
                    } else if isPureFolderContext {
                        guard app.showsInFolderContext else { continue }
                    } else if isMixedFileAndFolderContext {
                        guard app.showsInFileContext && app.showsInFolderContext else { continue }
                    } else {
                        guard app.showsInFileContext else { continue }
                    }
                    addItem(makeActionItem(
                        title: app.name,
                        symbol: app.symbolName,
                        appIconPath: app.appPath,
                        command: .openWithApp,
                        itemId: app.id,
                        targetPaths: openTargetPaths,
                        directoryPath: directoryPath,
                        isFromItemSelection: hasExplicitItems,
                        iconStyle: snap.iconStyle
                    ), placement: app.placement)
                }

            case .newFile:
                // Strictly show "New File" ONLY on empty container background or toolbar menu —
                // NEVER when right-clicking an existing folder, file, multi-selection, or sidebar item!
                if isContainerEmptySpaceMenu && !snap.fileTemplates.isEmpty && directoryPath != nil {
                    let newFileParent = NSMenuItem(title: L10n.tr("rc.new_file", language: lang), action: nil, keyEquivalent: "")
                    applyIcon(to: newFileParent, symbol: "doc.badge.plus", appPath: nil, style: snap.iconStyle)
                    let tplMenu = NSMenu()
                    for tpl in snap.fileTemplates {
                        tplMenu.addItem(makeActionItem(
                            title: tpl.title,
                            symbol: "doc",
                            command: .createNewFile,
                            itemId: tpl.id,
                            targetPaths: [],
                            directoryPath: directoryPath,
                            isFromItemSelection: false,
                            iconStyle: snap.iconStyle
                        ))
                    }
                    newFileParent.submenu = tplMenu
                    addItem(newFileParent, placement: snap.newFilePlacement)
                }

            case .builtInActions:
                // Built-in file & folder actions in user-defined order
                for cfg in snap.builtInActions where cfg.isEnabled {
                    if cfg.kind == .ocrImage || cfg.kind == .translateImage { continue }
                    switch cfg.kind {
                    case .copyPath:
                        // Only shown when right-clicking actual file(s) or folder(s); NEVER shown on empty container space!
                        if hasExplicitItems {
                            let defaultKey: String
                            if allSelectedAreFolders {
                                defaultKey = "rc.action.copy_folder_path"
                            } else if allSelectedAreFiles {
                                defaultKey = "rc.action.copy_file_path"
                            } else {
                                defaultKey = "rc.action.copy_path"
                            }
                            let copyPathTitle = cfg.resolvedDisplayTitle(language: lang, fallbackKey: defaultKey)
                            addItem(makeActionItem(
                                title: copyPathTitle,
                                symbol: cfg.kind.symbolName,
                                command: .copyPath,
                                targetPaths: explicitPaths,
                                directoryPath: directoryPath,
                                isFromItemSelection: true,
                                iconStyle: snap.iconStyle
                            ), placement: cfg.placement)
                        }

                    case .copyFileName:
                        if hasExplicitItems {
                            let defaultKey = allSelectedAreFolders ? "rc.action.copy_folder_name" : "rc.action.copy_filename"
                            addItem(makeActionItem(
                                title: cfg.resolvedDisplayTitle(language: lang, fallbackKey: defaultKey),
                                symbol: cfg.kind.symbolName,
                                command: .copyFileName,
                                targetPaths: explicitPaths,
                                directoryPath: directoryPath,
                                isFromItemSelection: true,
                                iconStyle: snap.iconStyle
                            ), placement: cfg.placement)
                        }

                    case .toggleHidden:
                        if hasExplicitItems && !hasProtectedSelection {
                            addItem(makeActionItem(
                                title: cfg.resolvedDisplayTitle(language: lang),
                                symbol: cfg.kind.symbolName,
                                command: .toggleHidden,
                                targetPaths: explicitPaths,
                                directoryPath: directoryPath,
                                isFromItemSelection: true,
                                iconStyle: snap.iconStyle
                            ), placement: cfg.placement)
                        }

                    case .airDrop:
                        if hasExplicitItems && !hasProtectedSelection {
                            addItem(makeActionItem(
                                title: cfg.resolvedDisplayTitle(language: lang),
                                symbol: cfg.kind.symbolName,
                                command: .airDrop,
                                targetPaths: explicitPaths,
                                directoryPath: directoryPath,
                                isFromItemSelection: true,
                                iconStyle: snap.iconStyle
                            ), placement: cfg.placement)
                        }

                    case .directDelete:
                        // Strictly shown ONLY on explicitly selected non-protected items; confirmation is always enforced by host.
                        if hasExplicitItems && !hasProtectedSelection {
                            addItem(makeActionItem(
                                title: cfg.resolvedDisplayTitle(language: lang),
                                symbol: cfg.kind.symbolName,
                                command: .directDelete,
                                targetPaths: explicitPaths,
                                directoryPath: directoryPath,
                                isFromItemSelection: true,
                                iconStyle: snap.iconStyle
                            ), placement: cfg.placement)
                        }

                    case .ocrImage, .translateImage:
                        break
                    }
                }

            case .quickFolders:
                // Quick Access Folders filtered by user-configurable context scope (defaults to empty folder space / toolbar)
                let showQuickFolders = !snap.quickFolders.isEmpty && snap.quickFoldersScope.matches(
                    hasExplicitItems: hasExplicitItems,
                    allSelectedAreFolders: allSelectedAreFolders,
                    allSelectedAreFiles: allSelectedAreFiles,
                    isSidebar: isSidebarMenu
                )
                if showQuickFolders {
                    let folderParent = NSMenuItem(title: L10n.tr("rc.quick_folders", language: lang), action: nil, keyEquivalent: "")
                    applyIcon(to: folderParent, symbol: "folder.badge.gearshape", appPath: nil, style: snap.iconStyle)
                    let fMenu = NSMenu()
                    for folder in snap.quickFolders {
                        fMenu.addItem(makeActionItem(
                            title: folder.title,
                            symbol: "folder",
                            command: .openQuickFolder,
                            itemId: folder.id,
                            targetPaths: [],
                            directoryPath: directoryPath,
                            isFromItemSelection: false,
                            iconStyle: snap.iconStyle
                        ))
                    }
                    folderParent.submenu = fMenu
                    addItem(folderParent, placement: snap.quickFoldersPlacement)
                }

            case .customShell:
                // Custom Shell Actions filtered per-action by user-configured context scope
                let matchingShells = snap.customShellActions.filter { sh in
                    let scope = sh.contextScope ?? .all
                    return scope.matches(
                        hasExplicitItems: hasExplicitItems,
                        allSelectedAreFolders: allSelectedAreFolders,
                        allSelectedAreFiles: allSelectedAreFiles,
                        isSidebar: isSidebarMenu
                    )
                }
                if !matchingShells.isEmpty {
                    let shellParent = NSMenuItem(title: L10n.tr("rc.custom_shell", language: lang), action: nil, keyEquivalent: "")
                    applyIcon(to: shellParent, symbol: "terminal", appPath: nil, style: snap.iconStyle)
                    let sMenu = NSMenu()
                    for sh in matchingShells {
                        let effectiveDir: String?
                        if (sh.contextScope == .foldersAndEmptySpace || sh.contextScope == .foldersOnly),
                           allSelectedAreFolders,
                           explicitItems.count == 1 {
                            effectiveDir = explicitItems[0].path
                        } else {
                            effectiveDir = directoryPath
                        }
                        sMenu.addItem(makeActionItem(
                            title: sh.title,
                            symbol: "chevron.right.square",
                            command: .runCustomShell,
                            itemId: sh.id,
                            targetPaths: openTargetPaths,
                            directoryPath: effectiveDir,
                            isFromItemSelection: hasExplicitItems,
                            iconStyle: snap.iconStyle
                        ))
                    }
                    shellParent.submenu = sMenu
                    addItem(shellParent, placement: snap.customShellPlacement)
                }
            }
        }

        if !subMenu.items.isEmpty {
            let parent = NSMenuItem(title: L10n.tr("rc.submenu_title", language: lang), action: nil, keyEquivalent: "")
            applyIcon(to: parent, symbol: "eye.circle", appPath: nil, style: snap.iconStyle)
            parent.submenu = subMenu
            topMenu.addItem(parent)
        }

        return topMenu.items.isEmpty ? nil : topMenu
    }

    // MARK: - Action Dispatch (Authenticated Socket with Cold-Start Launch & Retry)

    private func registerActionPayload(_ payload: MenuActionPayload) -> Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        let tag = nextActionTag
        nextActionTag = (nextActionTag >= 1_000_000) ? 1 : (nextActionTag + 1)
        actionPayloadsByTag[tag] = payload
        actionTagOrder.append(tag)
        while actionTagOrder.count > maxActionPayloads {
            let evicted = actionTagOrder.removeFirst()
            actionPayloadsByTag.removeValue(forKey: evicted)
        }
        return tag
    }

    private func resolveActionPayload(for sender: NSMenuItem) -> MenuActionPayload? {
        if sender.tag > 0 {
            stateLock.lock()
            let found = actionPayloadsByTag[sender.tag]
            stateLock.unlock()
            if let found {
                return found
            }
        }
        return sender.representedObject as? MenuActionPayload
    }

    private func makeActionItem(
        title: String,
        symbol: String,
        appIconPath: String? = nil,
        command: FinderActionCommand,
        itemId: String? = nil,
        targetPaths: [String],
        directoryPath: String?,
        isFromItemSelection: Bool,
        iconStyle: MenuIconStyle
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(handleMenuAction(_:)), keyEquivalent: "")
        item.target = self
        let payload = MenuActionPayload(
            command: command,
            itemId: itemId,
            targetPaths: targetPaths,
            directoryPath: directoryPath,
            isFromItemSelection: isFromItemSelection
        )
        item.tag = registerActionPayload(payload)
        item.representedObject = payload
        applyIcon(to: item, symbol: symbol, appPath: appIconPath, style: iconStyle)
        return item
    }

    private func applyIcon(to item: NSMenuItem, symbol: String, appPath: String?, style: MenuIconStyle) {
        switch style {
        case .none:
            return
        case .monochrome:
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                img.size = NSSize(width: 16, height: 16)
                item.image = img
            }
        case .original:
            if let path = appPath {
                stateLock.lock()
                if let cached = iconCache[path] {
                    stateLock.unlock()
                    item.image = cached
                } else {
                    stateLock.unlock()
                    let img = NSWorkspace.shared.icon(forFile: path)
                    img.size = NSSize(width: 16, height: 16)
                    stateLock.lock()
                    if iconCache.count >= maxIconCacheEntries {
                        iconCache.removeAll()
                    }
                    iconCache[path] = img
                    stateLock.unlock()
                    item.image = img
                }
            } else if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                img.size = NSSize(width: 16, height: 16)
                item.image = img
            }
        }
    }

    private static func isRegularDirectory(_ url: URL) -> Bool {
        if let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]) {
            return (values.isDirectory == true) && (values.isPackage != true)
        }
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) {
            return isDir.boolValue && !NSWorkspace.shared.isFilePackage(atPath: url.path)
        }
        return url.hasDirectoryPath
    }

    @objc private func handleMenuAction(_ sender: NSMenuItem) {
        guard let payload = resolveActionPayload(for: sender) else {
            Self.logger.error("Failed to resolve Finder menu payload (tag=\(sender.tag), title=\(sender.title, privacy: .public))")
            return
        }

        // For copy-path / copy-filename, write directly to the general pasteboard synchronously on the main thread
        // inside FinderSync so ⌘V works IMMEDIATELY (0ms) even if the host app is asleep, cold-starting, or IPC is busy.
        // We still forward the action to the host app so it can show the confirmation toast.
        if (payload.command == .copyPath || payload.command == .copyFileName),
           payload.isFromItemSelection,
           !payload.targetPaths.isEmpty {
            let text = payload.targetPaths
                .map { rawPath -> String in
                    let standardized = URL(fileURLWithPath: rawPath).standardizedFileURL
                    return payload.command == .copyFileName ? standardized.lastPathComponent : standardized.path
                }
                .joined(separator: "\n")
            let pb = NSPasteboard.general
            pb.clearContents()
            _ = pb.setString(text, forType: .string)
        }

        // Frozen target paths captured when the context menu was constructed (never mutated if selection shifts)
        let request = FinderActionRequest(
            requestID: UUID(),
            command: payload.command,
            targetPaths: payload.targetPaths,
            directoryPath: payload.directoryPath,
            itemId: payload.itemId,
            isFromItemSelection: payload.isFromItemSelection,
            timestamp: Date()
        )

        actionQueue.async { [weak self] in
            guard let self else { return }
            let isLaunchAction = (payload.command == .openSettings)
            let firstAttempt = self.ipcClient.sendActionDetailed(request, timeoutMilliseconds: isLaunchAction ? 3500 : 5000)
            if firstAttempt.unauthorized {
                self.handleUnauthorizedResponse()
            }
            if firstAttempt.delivered {
                if let fresh = self.ipcClient.fetchSnapshot(timeoutMilliseconds: 1200) {
                    self.applyFreshSnapshot(fresh)
                }
                if !firstAttempt.accepted {
                    if isLaunchAction {
                        self.openHostSettingsFallback()
                    } else {
                        DispatchQueue.main.async { NSSound.beep() }
                    }
                }
                return
            }

            // Host app not running yet (or IPC unreachable): launch our exact parent Oclix.app and retry delivery
            self.launchHostApp(activate: isLaunchAction)
            let maxAttempts = isLaunchAction ? 30 : 25
            for _ in 0..<maxAttempts {
                Thread.sleep(forTimeInterval: 0.16)
                let attempt = self.ipcClient.sendActionDetailed(request, timeoutMilliseconds: 3500)
                if attempt.unauthorized {
                    self.handleUnauthorizedResponse()
                }
                if attempt.delivered {
                    // Refresh snapshot once host is up so the very next right-click renders the full menu
                    if let fresh = self.ipcClient.fetchSnapshot(timeoutMilliseconds: 1200) {
                        self.applyFreshSnapshot(fresh)
                    }
                    if !attempt.accepted {
                        if isLaunchAction {
                            self.openHostSettingsFallback()
                        } else {
                            DispatchQueue.main.async { NSSound.beep() }
                        }
                    }
                    return
                }
            }
            if isLaunchAction {
                self.openHostSettingsFallback()
                return
            }
            // Retries exhausted without delivery: give audible error feedback instead of failing silently
            Self.logger.error("Failed to deliver Finder action \(payload.command.rawValue, privacy: .public) after retries")
            DispatchQueue.main.async { NSSound.beep() }
        }
    }

    private func openHostSettingsFallback() {
        guard let url = URL(string: "oclix://right-click") else { return }
        let appURL = parentHostAppURL()
        // Use Swift async/await NSWorkspace APIs instead of Objective-C completion handlers
        // so LaunchServices background callbacks never trip Swift 6's MainActor executor assertion.
        Task {
            if let appURL {
                let cfg = NSWorkspace.OpenConfiguration()
                cfg.activates = true
                do {
                    _ = try await NSWorkspace.shared.open([url], withApplicationAt: appURL, configuration: cfg)
                    return
                } catch {
                    // Fall through to default URL handler
                }
            }
            await MainActor.run {
                _ = NSWorkspace.shared.open(url)
            }
        }
    }

    private func parentHostAppURL() -> URL? {
        let candidate = Bundle.main.bundleURL
            .deletingLastPathComponent() // PlugIns
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // Oclix.app
        if candidate.pathExtension == "app" {
            return candidate
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: OclixIPC.hostBundleIdentifier)
    }

    private func launchHostApp(activate: Bool) {
        let hostBundleID = OclixIPC.hostBundleIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: hostBundleID)
        if let appURL = parentHostAppURL(), (running.isEmpty || activate) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = activate
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
        }
    }
}

private final class MenuActionPayload: NSObject, @unchecked Sendable {
    let command: FinderActionCommand
    let itemId: String?
    let targetPaths: [String]
    let directoryPath: String?
    let isFromItemSelection: Bool

    init(
        command: FinderActionCommand,
        itemId: String?,
        targetPaths: [String],
        directoryPath: String?,
        isFromItemSelection: Bool
    ) {
        self.command = command
        self.itemId = itemId
        self.targetPaths = targetPaths
        self.directoryPath = directoryPath
        self.isFromItemSelection = isFromItemSelection
    }
}
