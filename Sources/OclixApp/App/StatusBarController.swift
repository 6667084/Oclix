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

        // Install transparent drag-and-drop receiver so users can drop images or PDFs onto the menu bar icon for OCR
        let dropView = StatusBarDropView(frame: button.bounds)
        dropView.autoresizingMask = [.width, .height]
        dropView.onFilesDropped = { [weak self] urls in
            Task { @MainActor in
                await self?.coordinator.performOCR(fileURLs: urls)
            }
        }
        button.addSubview(dropView)
        dropOverlayView = dropView
    }

    public func rebuildMenu() {
        let lang = coordinator.settings.language
        let menu = NSMenu()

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

        menu.addItem(.separator())

        // Recent history submenu
        let recentParent = NSMenuItem(title: L10n.tr("menu.recent_history", language: lang), action: nil, keyEquivalent: "")
        recentParent.image = NSImage(systemSymbolName: "clock.arrow.circlepath", accessibilityDescription: nil)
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
            title: L10n.tr("menu.open_settings", language: lang),
            symbol: "gearshape",
            shortcutHint: "⌘,",
            action: #selector(handleOpenSettings)
        ))

        let hint = NSMenuItem(title: L10n.tr("menu.drop_hint", language: lang), action: nil, keyEquivalent: "")
        hint.isEnabled = false
        menu.addItem(.separator())
        menu.addItem(hint)
        menu.addItem(.separator())

        menu.addItem(makeItem(
            title: L10n.tr("menu.quit", language: lang),
            symbol: "power",
            shortcutHint: "⌘Q",
            action: #selector(handleQuit)
        ))

        statusItem.menu = menu
    }

    private func makeItem(title: String, symbol: String, shortcutHint: String?, action: Selector) -> NSMenuItem {
        let displayTitle = shortcutHint.map { "\(title)  [\($0)]" } ?? title
        let item = NSMenuItem(title: displayTitle, action: action, keyEquivalent: "")
        item.target = self
        if let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            img.size = NSSize(width: 15, height: 15)
            item.image = img
        }
        return item
    }

    @objc private func handleUnifiedCapture() { coordinator.triggerCapture(mode: .unifiedToolbar) }
    @objc private func handleCaptureOCR() { coordinator.triggerCapture(mode: .directOCR) }
    @objc private func handleCaptureTranslate() { coordinator.triggerCapture(mode: .directTranslate) }
    @objc private func handleClipboardOCR() { coordinator.triggerClipboardOCR() }
    @objc private func handleSelectionTranslate() { coordinator.triggerSelectionTranslate() }
    @objc private func handleToggleHover() {
        coordinator.updateSettings { $0.translation.hoverEnabled.toggle() }
    }
    @objc private func handleOpenDashboard() { router.openDashboard(tab: .overview) }
    @objc private func handleOpenPermissions() { router.openDashboard(tab: .permissions) }
    @objc private func handleOpenSettings() { router.openDashboard(tab: .settings) }
    @objc private func handleQuit() { NSApp.terminate(nil) }

    @objc private func handleCopyHistoryItem(_ sender: NSMenuItem) {
        guard let text = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

private final class StatusBarDropView: NSView {
    var onFilesDropped: (([URL]) -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Pass clicks through to NSStatusBarButton while still receiving drag operations
        nil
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
