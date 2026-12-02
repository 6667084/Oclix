import AppKit
import Foundation
import OclixCore
import UniformTypeIdentifiers

@MainActor
public final class StatusBarController: NSObject {
    private let statusItem: NSStatusItem
    private let coordinator: AppCoordinator
    private let router: WindowRouter
    private var dropOverlayView: StatusBarDropView?

    public init(coordinator: AppCoordinator, router: WindowRouter) {
        self.coordinator = coordinator
        self.router = router
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        setupButton()
        rebuildMenu()

        coordinator.onMenuRefreshNeeded = { [weak self] in
            self?.rebuildMenu()
        }
    }

    private func setupButton() {
        guard let button = statusItem.button else { return }
        if let symbol = NSImage(systemSymbolName: "eye.circle.fill", accessibilityDescription: "Oclix") {
            symbol.isTemplate = true
            button.image = symbol
        } else {
            button.title = "Ox"
        }
        button.toolTip = "Oclix"

        let dropView = StatusBarDropView(frame: button.bounds)
        dropView.autoresizingMask = [.width, .height]
        dropView.onFilesDropped = { [weak self] urls in
            self?.coordinator.startFileOCR(fileURLs: urls)
        }
        dropView.onButtonClicked = { [weak button] in
            button?.performClick(nil)
        }
        button.addSubview(dropView)
        dropOverlayView = dropView
    }

    public func rebuildMenu() {
        let lang = coordinator.settings.language
        let menu = NSMenu()

        // Highlight one-click update right at the top when a newer release is available
        if let update = UpdateManager.shared.state.availableUpdate {
            let updateItem = makeItem(
                title: L10n.tr("menu.update_ready", language: lang, update.version.description),
                symbol: "arrow.down.circle.fill",
                shortcutHint: nil,
                action: #selector(handleInstallAvailableUpdate)
            )
            menu.addItem(updateItem)
            menu.addItem(.separator())
        }

        // Capture & Visual actions
        if coordinator.settings.enableOCRModule || coordinator.settings.enableTranslationModule {
            menu.addItem(makeItem(
                title: L10n.tr("menu.unified_capture", language: lang),
                symbol: "viewfinder",
                shortcutHint: coordinator.settings.shortcuts[.unifiedCapture]?.displayString,
                action: #selector(handleUnifiedCapture)
            ))
        }

        if coordinator.settings.enableOCRModule {
            menu.addItem(makeItem(
                title: L10n.tr("menu.capture_ocr", language: lang),
                symbol: "text.viewfinder",
                shortcutHint: coordinator.settings.shortcuts[.captureOCR]?.displayString,
                action: #selector(handleCaptureOCR)
            ))
            menu.addItem(makeItem(
                title: L10n.tr("menu.clipboard_ocr", language: lang),
                symbol: "doc.on.clipboard",
                shortcutHint: coordinator.settings.shortcuts[.clipboardOCR]?.displayString,
                action: #selector(handleClipboardOCR)
            ))
        }

        if coordinator.settings.enableTranslationModule {
            menu.addItem(makeItem(
                title: L10n.tr("menu.capture_translate", language: lang),
                symbol: "translate",
                shortcutHint: coordinator.settings.shortcuts[.captureTranslate]?.displayString,
                action: #selector(handleCaptureTranslate)
            ))
            menu.addItem(makeItem(
                title: L10n.tr("menu.selection_translate", language: lang),
                symbol: "character.cursor.ibeam",
                shortcutHint: coordinator.settings.shortcuts[.selectionTranslate]?.displayString,
                action: #selector(handleSelectionTranslate)
            ))

            let hoverItem = makeItem(
                title: L10n.tr("menu.hover_translate", language: lang),
                symbol: "cursorarrow.rays",
                shortcutHint: coordinator.settings.translation.hoverTriggerKey.displayName,
                action: #selector(handleToggleHover)
            )
            hoverItem.state = coordinator.settings.translation.hoverEnabled ? .on : .off
            menu.addItem(hoverItem)
        }

        if !coordinator.settings.enableOCRModule || !coordinator.settings.enableTranslationModule {
            let disabledHint = makeItem(
                title: L10n.tr("menu.manage_modules", language: lang),
                symbol: "switch.2",
                shortcutHint: nil,
                action: #selector(handleOpenModules)
            )
            menu.addItem(disabledHint)
        }

        menu.addItem(.separator())

        // Recent history submenu
        let recentParent = NSMenuItem(title: L10n.tr("menu.recent_history", language: lang), action: nil, keyEquivalent: "")
        recentParent.image = configuredMenuSymbol("clock.arrow.circlepath")
        let recentMenu = NSMenu()
        if coordinator.history.isEmpty {
            let empty = NSMenuItem(title: L10n.tr("menu.no_history", language: lang), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            recentMenu.addItem(empty)
        } else {
            for record in coordinator.history.prefix(8) {
                let preview = (record.resultText ?? record.sourceText)
                    .replacingOccurrences(of: "\n", with: " ")
                    .prefix(44)
                let item = NSMenuItem(title: String(preview), action: #selector(handleCopyHistoryItem(_:)), keyEquivalent: "")
                item.target = self
                item.representedObject = record.resultText ?? record.sourceText
                recentMenu.addItem(item)
            }
        }
        recentParent.submenu = recentMenu
        menu.addItem(recentParent)

        menu.addItem(.separator())

        menu.addItem(makeItem(
            title: L10n.tr("menu.open_dashboard", language: lang),
            symbol: "rectangle.grid.2x2",
            shortcutHint: nil,
            action: #selector(handleOpenDashboard)
        ))
        menu.addItem(makeItem(
            title: L10n.tr("menu.permission_doctor", language: lang),
            symbol: "checkmark.shield",
            shortcutHint: nil,
            action: #selector(handleOpenPermissions)
        ))
        menu.addItem(makeItem(
            title: L10n.tr("menu.check_updates", language: lang),
            symbol: "arrow.triangle.2.circlepath",
            shortcutHint: nil,
            action: #selector(handleCheckUpdates)
        ))

        let settingsItem = makeItem(
            title: L10n.tr("menu.open_settings", language: lang),
            symbol: "gearshape",
            shortcutHint: nil,
            action: #selector(handleOpenSettings),
            keyEquivalent: ","
        )
        menu.addItem(settingsItem)

        let hint = NSMenuItem(title: L10n.tr("menu.drop_hint", language: lang), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(hint)
        menu.addItem(.separator())

        menu.addItem(makeItem(
            title: L10n.tr("menu.quit", language: lang),
            symbol: "power",
            shortcutHint: nil,
            action: #selector(handleQuit),
            keyEquivalent: "q"
        ))

        statusItem.menu = menu
    }

    private func configuredMenuSymbol(_ symbol: String) -> NSImage? {
        let cfg = NSImage.SymbolConfiguration(pointSize: 13.5, weight: .regular)
        return NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(cfg)
    }

    private func makeItem(
        title: String,
        symbol: String,
        shortcutHint: String?,
        action: Selector,
        keyEquivalent: String = ""
    ) -> NSMenuItem {
        let displayTitle = shortcutHint.map { "\(title)  [\($0)]" } ?? title
        let item = NSMenuItem(title: displayTitle, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.image = configuredMenuSymbol(symbol)
        return item
    }

    @objc private func handleUnifiedCapture() { coordinator.triggerCapture(mode: .unifiedToolbar) }
    @objc private func handleCaptureOCR() { coordinator.triggerCapture(mode: .directOCR) }
    @objc private func handleCaptureTranslate() { coordinator.triggerCapture(mode: .directTranslate) }
    @objc private func handleClipboardOCR() { coordinator.triggerClipboardOCR() }
    @objc private func handleSelectionTranslate() { coordinator.triggerSelectionTranslate() }
    @objc private func handleToggleHover() {
        coordinator.toggleHoverWithFeedback()
    }
    @objc private func handleOpenDashboard() { router.openDashboard(tab: nil) }
    @objc private func handleOpenPermissions() { router.openDashboard(tab: .permissions) }
    @objc private func handleOpenModules() {
        router.selectedSettingsTab = .modules
        router.openDashboard(tab: .settings)
    }
    @objc private func handleOpenSettings() {
        router.openDashboard(tab: .settings)
    }
    @objc private func handleCheckUpdates() {
        router.selectedSettingsTab = .backup
        router.openDashboard(tab: .settings)
        Task { @MainActor in
            await UpdateManager.shared.checkForUpdates(userInitiated: true, language: coordinator.settings.language)
        }
    }
    @objc private func handleInstallAvailableUpdate() {
        router.selectedSettingsTab = .backup
        router.openDashboard(tab: .settings)
        if let info = UpdateManager.shared.state.availableUpdate {
            let lang = coordinator.settings.language
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.alertStyle = .informational
            alert.messageText = L10n.tr("update.available_title", language: lang, info.version.description)
            alert.informativeText = L10n.tr("update.available_desc", language: lang)
            alert.addButton(withTitle: L10n.tr("update.install_restart", language: lang, info.version.description))
            alert.addButton(withTitle: L10n.tr("common.cancel", language: lang))
            if alert.runModal() == .alertFirstButtonReturn {
                UpdateManager.shared.installUpdateAndRestart(info, language: lang)
            }
        }
    }
    @objc private func handleQuit() { NSApp.terminate(nil) }

    @objc private func handleCopyHistoryItem(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.setString(text, forType: .string)
        coordinator.toastController.showMessage(
            L10n.tr(ok ? "common.copied" : "ocr.copy_failed", language: coordinator.settings.language),
            style: ok ? .success : .error
        )
    }
}

private final class StatusBarDropView: NSView {
    var onFilesDropped: (([URL]) -> Void)?
    var onButtonClicked: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onButtonClicked?()
    }

    override func rightMouseDown(with event: NSEvent) {
        onButtonClicked?()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        extractSupportedURLs(from: sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = extractSupportedURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onFilesDropped?(urls)
        return true
    }

    private func extractSupportedURLs(from info: NSDraggingInfo) -> [URL] {
        let allowed = Set(["png", "jpg", "jpeg", "webp", "heic", "heif", "tiff", "tif", "bmp", "gif", "pdf"])
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.filter { allowed.contains($0.pathExtension.lowercased()) }
    }
}
