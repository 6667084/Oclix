import AppKit
import FinderSync
import Foundation
import OclixCore

@objc(OclixFinderSync)
final class OclixFinderSync: FIFinderSync, @unchecked Sendable {
    private let configStore = SharedConfigStore()
    private let ipcClient: OclixIPCClient
    private let snapshotQueue = DispatchQueue(label: "io.github.6667084.oclix.findersync.snapshot", qos: .userInitiated)
    private let actionQueue = DispatchQueue(label: "io.github.6667084.oclix.findersync.action", qos: .userInitiated)
    private let stateLock = NSLock()

    private var snapshot: FinderMenuSnapshot
    private var hasAuthenticatedSnapshot: Bool
    private var lastSnapshotFetchAt: Date = .distantPast
    private var snapshotFetchInFlight = false
    private var iconCache: [String: NSImage] = [:]
    private let maxIconCacheEntries = 64
    private var workspaceObservers: [NSObjectProtocol] = []
    private var dncObservers: [NSObjectProtocol] = []

    private static let visualExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif", "pdf"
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
                // Host app was likely atomically upgraded while this older extension process remained alive;
                // exit cleanly so macOS pkd/Finder immediately respawns the updated embedded .appex.
                Darwin.exit(0)
            }
            guard let fresh = detailed.snapshot else { return }
            self.applyFreshSnapshot(fresh)
        }
    }

    private func applyFreshSnapshot(_ fresh: FinderMenuSnapshot) {
        stateLock.lock()
        let changed = !Self.snapshotContentEquals(self.snapshot, fresh) || !self.hasAuthenticatedSnapshot
        self.lastSnapshotFetchAt = Date()
        if changed {
            let validPaths = Set(fresh.externalApps.map(\.appPath))
            self.iconCache = self.iconCache.filter { validPaths.contains($0.key) }
            self.snapshot = fresh
            self.hasAuthenticatedSnapshot = true
        }
        stateLock.unlock()

        if changed {
            self.configStore.cacheFinderSnapshotInDefaults(fresh)
        }
    }

    private static func snapshotContentEquals(_ a: FinderMenuSnapshot, _ b: FinderMenuSnapshot) -> Bool {
        a.isEnabled == b.isEnabled
            && a.language == b.language
            && a.iconStyle == b.iconStyle
            && a.enableOCRBridge == b.enableOCRBridge
            && a.enableTranslateBridge == b.enableTranslateBridge
            && a.externalApps == b.externalApps
            && a.builtInActions == b.builtInActions
            && a.newFilePlacement == b.newFilePlacement
            && a.fileTemplates == b.fileTemplates
            && a.quickFoldersPlacement == b.quickFoldersPlacement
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
        let (snap, hasAuth) = currentSnapshotState()
        pullSnapshotAsync(force: !hasAuth)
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
        let containerTargets: [URL] = !selectedURLs.isEmpty ? selectedURLs : (targetedURL.map { [$0] } ?? [])
        let directoryPath = targetedURL?.path

        let lang = snap.language
        let hasVisualTargets = hasExplicitItems && explicitItems.contains {
            Self.visualExtensions.contains($0.pathExtension.lowercased())
        }

        let topMenu = NSMenu(title: "Oclix")
        let subMenu = NSMenu(title: L10n.tr("rc.submenu_title", language: lang))

        func addItem(_ item: NSMenuItem, placement: MenuPlacement) {
            if placement == .topLevel && menuKind != .toolbarItemMenu {
                topMenu.addItem(item)
            } else {
                subMenu.addItem(item)
            }
        }

        // 1. Visual OCR & Translate bridge items (explicitly selected images/PDFs only)
        if hasVisualTargets {
            let visualPaths = explicitItems
                .filter { Self.visualExtensions.contains($0.pathExtension.lowercased()) }
                .map(\.path)

            if snap.enableOCRBridge,
               let cfg = snap.builtInActions.first(where: { $0.kind == .ocrImage }), cfg.isEnabled {
                addItem(makeActionItem(
                    title: L10n.tr("rc.action.ocr_image", language: lang),
                    symbol: "text.viewfinder",
                    command: .ocrFiles,
                    targetPaths: visualPaths,
                    directoryPath: directoryPath,
                    isFromItemSelection: true,
                    iconStyle: snap.iconStyle
                ), placement: cfg.placement)
            }
            if snap.enableTranslateBridge,
               let cfg = snap.builtInActions.first(where: { $0.kind == .translateImage }), cfg.isEnabled {
                addItem(makeActionItem(
                    title: L10n.tr("rc.action.translate_image", language: lang),
                    symbol: "translate",
                    command: .translateFiles,
                    targetPaths: visualPaths,
                    directoryPath: directoryPath,
                    isFromItemSelection: true,
                    iconStyle: snap.iconStyle
                ), placement: cfg.placement)
            }
        }

        // 2. External Apps (Open With)
        let openTargetPaths = containerTargets.map(\.path)
        for app in snap.externalApps {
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

        // 3. New File Templates submenu (container / folder context)
        if !snap.fileTemplates.isEmpty && directoryPath != nil {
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

        // 4. Built-in file actions
        let explicitPaths = explicitItems.map(\.path)
        for cfg in snap.builtInActions where cfg.isEnabled {
            if cfg.kind == .ocrImage || cfg.kind == .translateImage { continue }
            switch cfg.kind {
            case .copyPath:
                if !openTargetPaths.isEmpty {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.copy_path", language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .copyPath,
                        targetPaths: openTargetPaths,
                        directoryPath: directoryPath,
                        isFromItemSelection: hasExplicitItems,
                        iconStyle: snap.iconStyle
                    ), placement: cfg.placement)
                }

            case .copyFileName:
                if hasExplicitItems {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.copy_filename", language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .copyFileName,
                        targetPaths: explicitPaths,
                        directoryPath: directoryPath,
                        isFromItemSelection: true,
                        iconStyle: snap.iconStyle
                    ), placement: cfg.placement)
                }

            case .toggleHidden:
                if hasExplicitItems {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.toggle_hidden", language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .toggleHidden,
                        targetPaths: explicitPaths,
                        directoryPath: directoryPath,
                        isFromItemSelection: true,
                        iconStyle: snap.iconStyle
                    ), placement: cfg.placement)
                }

            case .airDrop:
                if hasExplicitItems {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.airdrop", language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .airDrop,
                        targetPaths: explicitPaths,
                        directoryPath: directoryPath,
                        isFromItemSelection: true,
                        iconStyle: snap.iconStyle
                    ), placement: cfg.placement)
                }

            case .directDelete:
                // Strictly shown ONLY on explicitly selected items in an item menu; confirmation is always enforced by host.
                if hasExplicitItems {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.direct_delete", language: lang),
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

        // 5. Quick Access Folders
        if !snap.quickFolders.isEmpty {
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

        // 6. Custom Shell Actions
        if !snap.customShellActions.isEmpty {
            let shellParent = NSMenuItem(title: L10n.tr("rc.custom_shell", language: lang), action: nil, keyEquivalent: "")
            applyIcon(to: shellParent, symbol: "terminal", appPath: nil, style: snap.iconStyle)
            let sMenu = NSMenu()
            for sh in snap.customShellActions {
                sMenu.addItem(makeActionItem(
                    title: sh.title,
                    symbol: "chevron.right.square",
                    command: .runCustomShell,
                    itemId: sh.id,
                    targetPaths: openTargetPaths,
                    directoryPath: directoryPath,
                    isFromItemSelection: hasExplicitItems,
                    iconStyle: snap.iconStyle
                ))
            }
            shellParent.submenu = sMenu
            addItem(shellParent, placement: snap.customShellPlacement)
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
        item.representedObject = MenuActionPayload(
            command: command,
            itemId: itemId,
            targetPaths: targetPaths,
            directoryPath: directoryPath,
            isFromItemSelection: isFromItemSelection
        )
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

    @objc private func handleMenuAction(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? MenuActionPayload else { return }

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
            let firstAttempt = self.ipcClient.sendAction(request)
            if firstAttempt.delivered {
                if !firstAttempt.accepted {
                    if payload.command == .openSettings {
                        self.openHostSettingsFallback()
                    } else {
                        DispatchQueue.main.async { NSSound.beep() }
                    }
                }
                return
            }

            // Host app not running yet: cold-launch our exact parent Oclix.app and retry delivery with identical requestID
            self.launchHostAppIfNotRunning()
            for _ in 0..<25 {
                Thread.sleep(forTimeInterval: 0.16)
                let attempt = self.ipcClient.sendAction(request)
                if attempt.delivered {
                    // Refresh snapshot once host is up
                    if let fresh = self.ipcClient.fetchSnapshot() {
                        self.applyFreshSnapshot(fresh)
                    }
                    if !attempt.accepted {
                        if payload.command == .openSettings {
                            self.openHostSettingsFallback()
                        } else {
                            DispatchQueue.main.async { NSSound.beep() }
                        }
                    }
                    return
                }
            }
            if payload.command == .openSettings {
                self.openHostSettingsFallback()
                return
            }
            // Retries exhausted without delivery: give audible error feedback instead of failing silently
            DispatchQueue.main.async { NSSound.beep() }
        }
    }

    private func openHostSettingsFallback() {
        if let url = URL(string: "oclix://settings") {
            DispatchQueue.main.async {
                NSWorkspace.shared.open(url)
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

    private func launchHostAppIfNotRunning() {
        let hostBundleID = OclixIPC.hostBundleIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: hostBundleID)
        if running.isEmpty, let appURL = parentHostAppURL() {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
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
