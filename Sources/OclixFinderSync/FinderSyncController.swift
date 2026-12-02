import AppKit
import FinderSync
import Foundation
import OclixCore

@objc(OclixFinderSync)
final class OclixFinderSync: FIFinderSync, @unchecked Sendable {
    private let configStore = SharedConfigStore()
    private var snapshot: FinderMenuSnapshot
    private var iconCache: [String: NSImage] = [:]

    private static let visualExtensions: Set<String> = [
        "png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif", "pdf"
    ]

    override init() {
        self.snapshot = configStore.loadFinderSnapshot()
        super.init()

        refreshMonitoredDirectories()
        observeVolumeMounts()
        observeSnapshotUpdates()

        // Notify main app that Finder extension is live so it pushes the latest menu snapshot
        DistributedNotificationCenter.default().postNotificationName(
            OclixIPC.finderHelloNotification,
            object: nil,
            userInfo: nil,
            deliverImmediately: true
        )
    }

    deinit {
        DistributedNotificationCenter.default().removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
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
        nc.addObserver(
            forName: NSWorkspace.didMountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshMonitoredDirectories()
        }
        nc.addObserver(
            forName: NSWorkspace.didUnmountNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshMonitoredDirectories()
        }
    }

    private func observeSnapshotUpdates() {
        DistributedNotificationCenter.default().addObserver(
            forName: OclixIPC.snapshotSyncNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let self,
                  let json = notification.userInfo?[OclixIPC.payloadKey] as? String,
                  let decoded = self.configStore.decodeFinderSnapshot(from: json) else {
                return
            }
            self.snapshot = decoded
            self.configStore.cacheFinderSnapshotInDefaults(decoded)
            self.iconCache.removeAll()
        }
    }

    // MARK: - Context Menu Rendering

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard snapshot.isEnabled else { return nil }
        switch menuKind {
        case .contextualMenuForItems, .contextualMenuForContainer, .contextualMenuForSidebar, .toolbarItemMenu:
            break
        @unknown default:
            return nil
        }

        let lang = snapshot.language
        let rc = snapshot.rightClick
        let targets = resolvedTargetURLs()
        let hasVisualTargets = targets.contains { Self.visualExtensions.contains($0.pathExtension.lowercased()) }
        let optionPressed = NSEvent.modifierFlags.contains(.option)

        let topMenu = NSMenu(title: "Oclix")
        let subMenu = NSMenu(title: L10n.tr("rc.submenu_title", language: lang))

        func addItem(_ item: NSMenuItem, placement: MenuPlacement) {
            if placement == .topLevel && menuKind != .toolbarItemMenu {
                topMenu.addItem(item)
            } else {
                subMenu.addItem(item)
            }
        }

        // 1. Visual OCR & Translate bridge items when images/PDFs are selected
        if hasVisualTargets {
            if snapshot.enableOCRBridge,
               let cfg = rc.builtInActions.first(where: { $0.kind == .ocrImage }), cfg.isEnabled {
                let item = makeActionItem(
                    title: L10n.tr("rc.action.ocr_image", language: lang),
                    symbol: "text.viewfinder",
                    command: .ocrFiles
                )
                addItem(item, placement: cfg.placement)
            }
            if snapshot.enableTranslateBridge,
               let cfg = rc.builtInActions.first(where: { $0.kind == .translateImage }), cfg.isEnabled {
                let item = makeActionItem(
                    title: L10n.tr("rc.action.translate_image", language: lang),
                    symbol: "translate",
                    command: .translateFiles
                )
                addItem(item, placement: cfg.placement)
            }
        }

        // 2. External Apps (Open With)
        for app in rc.externalApps where app.isEnabled {
            let item = makeActionItem(
                title: "\(app.name)",
                symbol: app.symbolName,
                appIconPath: app.appPath,
                command: .openWithApp,
                itemId: app.id
            )
            addItem(item, placement: app.placement)
        }

        // 3. New File Templates submenu
        let enabledTemplates = rc.fileTemplates.filter(\.isEnabled)
        if !enabledTemplates.isEmpty {
            let newFileParent = NSMenuItem(title: L10n.tr("rc.new_file", language: lang), action: nil, keyEquivalent: "")
            applyIcon(to: newFileParent, symbol: "doc.badge.plus", appPath: nil)
            let tplMenu = NSMenu()
            for tpl in enabledTemplates {
                let tplItem = makeActionItem(
                    title: tpl.localizedName(language: lang),
                    symbol: "doc",
                    command: .createNewFile,
                    itemId: tpl.id
                )
                tplMenu.addItem(tplItem)
            }
            newFileParent.submenu = tplMenu
            addItem(newFileParent, placement: rc.newFilePlacement)
        }

        // 4. Built-in file actions (Copy Path, Copy Name, Toggle Hidden, AirDrop, Direct Delete)
        for cfg in rc.builtInActions where cfg.isEnabled {
            if cfg.kind == .ocrImage || cfg.kind == .translateImage { continue }
            switch cfg.kind {
            case .copyPath:
                addItem(makeActionItem(
                    title: L10n.tr("rc.action.copy_path", language: lang),
                    symbol: cfg.kind.symbolName,
                    command: .copyPath
                ), placement: cfg.placement)

            case .copyFileName:
                if !targets.isEmpty {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.copy_filename", language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .copyFileName
                    ), placement: cfg.placement)
                }

            case .toggleHidden:
                if !targets.isEmpty {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.toggle_hidden", language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .toggleHidden
                    ), placement: cfg.placement)
                }

            case .airDrop:
                if !targets.isEmpty {
                    addItem(makeActionItem(
                        title: L10n.tr("rc.action.airdrop", language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .airDrop
                    ), placement: cfg.placement)
                }

            case .directDelete:
                if !targets.isEmpty {
                    let titleKey = optionPressed ? "rc.action.direct_delete_immediate" : "rc.action.direct_delete"
                    addItem(makeActionItem(
                        title: L10n.tr(titleKey, language: lang),
                        symbol: cfg.kind.symbolName,
                        command: .directDelete,
                        skipConfirmation: optionPressed
                    ), placement: cfg.placement)
                }

            case .ocrImage, .translateImage:
                break
            }
        }

        // 5. Quick Access Folders
        let enabledFolders = rc.quickFolders.filter(\.isEnabled)
        if !enabledFolders.isEmpty {
            let folderParent = NSMenuItem(title: L10n.tr("rc.quick_folders", language: lang), action: nil, keyEquivalent: "")
            applyIcon(to: folderParent, symbol: "folder.badge.gearshape", appPath: nil)
            let fMenu = NSMenu()
            for folder in enabledFolders {
                fMenu.addItem(makeActionItem(
                    title: folder.name,
                    symbol: "folder",
                    command: .openQuickFolder,
                    itemId: folder.id
                ))
            }
            folderParent.submenu = fMenu
            addItem(folderParent, placement: rc.quickFoldersPlacement)
        }

        // 6. Custom Shell Actions
        let enabledShells = rc.customShellActions.filter(\.isEnabled)
        if !enabledShells.isEmpty {
            let shellParent = NSMenuItem(title: L10n.tr("rc.custom_shell", language: lang), action: nil, keyEquivalent: "")
            applyIcon(to: shellParent, symbol: "terminal", appPath: nil)
            let sMenu = NSMenu()
            for sh in enabledShells {
                sMenu.addItem(makeActionItem(
                    title: sh.name,
                    symbol: "chevron.right.square",
                    command: .runCustomShell,
                    itemId: sh.id
                ))
            }
            shellParent.submenu = sMenu
            addItem(shellParent, placement: rc.customShellPlacement)
        }

        if !subMenu.items.isEmpty {
            let parent = NSMenuItem(title: L10n.tr("rc.submenu_title", language: lang), action: nil, keyEquivalent: "")
            applyIcon(to: parent, symbol: "eye.circle", appPath: nil)
            parent.submenu = subMenu
            topMenu.addItem(parent)
        }

        return topMenu.items.isEmpty ? nil : topMenu
    }

    // MARK: - Action Dispatch

    private func makeActionItem(
        title: String,
        symbol: String,
        appIconPath: String? = nil,
        command: FinderActionCommand,
        itemId: String? = nil,
        skipConfirmation: Bool = false
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(handleMenuAction(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = MenuActionPayload(
            command: command,
            itemId: itemId,
            skipConfirmation: skipConfirmation
        )
        applyIcon(to: item, symbol: symbol, appPath: appIconPath)
        return item
    }

    private func applyIcon(to item: NSMenuItem, symbol: String, appPath: String?) {
        switch snapshot.rightClick.iconStyle {
        case .none:
            return
        case .monochrome:
            if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
                img.size = NSSize(width: 16, height: 16)
                item.image = img
            }
        case .original:
            if let path = appPath {
                if let cached = iconCache[path] {
                    item.image = cached
                } else {
                    let img = NSWorkspace.shared.icon(forFile: path)
                    img.size = NSSize(width: 16, height: 16)
                    iconCache[path] = img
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
        let targets = resolvedTargetURLs().map(\.path)
        let dirPath = FIFinderSyncController.default().targetedURL()?.path

        let request = FinderActionRequest(
            command: payload.command,
            targetPaths: targets,
            directoryPath: dirPath,
            itemId: payload.itemId,
            skipConfirmation: payload.skipConfirmation
        )

        guard let json = request.toJSONString() else { return }

        // Ensure host Oclix.app is running if needed
        launchHostAppIfNotRunning()

        DistributedNotificationCenter.default().postNotificationName(
            OclixIPC.finderActionNotification,
            object: nil,
            userInfo: [OclixIPC.payloadKey: json],
            deliverImmediately: true
        )
    }

    private func resolvedTargetURLs() -> [URL] {
        let controller = FIFinderSyncController.default()
        if let selected = controller.selectedItemURLs(), !selected.isEmpty {
            return selected
        }
        if let target = controller.targetedURL() {
            return [target]
        }
        return []
    }

    private func launchHostAppIfNotRunning() {
        let hostBundleID = "io.github.6667084.oclix"
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: hostBundleID)
        if running.isEmpty,
           let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: hostBundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            NSWorkspace.shared.openApplication(at: appURL, configuration: cfg)
        }
    }
}

private final class MenuActionPayload: NSObject {
    let command: FinderActionCommand
    let itemId: String?
    let skipConfirmation: Bool

    init(command: FinderActionCommand, itemId: String?, skipConfirmation: Bool) {
        self.command = command
        self.itemId = itemId
        self.skipConfirmation = skipConfirmation
    }
}
