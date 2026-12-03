import AppKit
import Foundation
import ImageIO
import OclixCore
import UniformTypeIdentifiers

@MainActor
public final class PinnedImageController {
    private var windows: [UUID: PinWindow] = [:]

    public init() {}

    public func pin(
        image: CGImage,
        initialRect: CGRect,
        language: AppLanguage,
        onOCR: @escaping (CGImage) -> Void,
        onTranslate: @escaping (CGImage, CGRect) -> Void,
        onStatusMessage: ((String, Bool) -> Void)? = nil
    ) {
        let id = UUID()

        // Preserve exact aspect ratio even when clamping very small selections up to minimum usable size
        let rawW = max(1, initialRect.width)
        let rawH = max(1, initialRect.height)
        let minScale = max(1.0, max(64.0 / rawW, 48.0 / rawH))
        let displaySize = CGSize(width: (rawW * minScale).rounded(), height: (rawH * minScale).rounded())

        let nsImage = NSImage(cgImage: image, size: displaySize)
        let frame = CGRect(origin: initialRect.origin, size: displaySize)

        let window = PinWindow(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.onEscapePressed = { [weak self] in
            self?.close(id: id)
        }

        let view = PinnedImageView(
            image: nsImage,
            cgImage: image,
            language: language,
            onOCR: { onOCR(image) },
            onTranslate: { [weak window] in
                let rect = window?.frame ?? frame
                onTranslate(image, rect)
            },
            onStatusMessage: onStatusMessage,
            onClose: { [weak self] in
                self?.close(id: id)
            }
        )
        window.contentView = view
        window.orderFrontRegardless()
        windows[id] = window
    }

    public func close(id: UUID) {
        if let win = windows.removeValue(forKey: id) {
            win.orderOut(nil)
            DispatchQueue.main.async {
                _ = win
            }
        }
    }

    public func closeAll() {
        let retiring = Array(windows.values)
        for win in retiring {
            win.orderOut(nil)
        }
        windows.removeAll()
        if !retiring.isEmpty {
            DispatchQueue.main.async {
                _ = retiring
            }
        }
    }
}

private final class PinWindow: NSPanel {
    var onEscapePressed: (() -> Void)?
    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) {
        onEscapePressed?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { // ESC
            onEscapePressed?()
            return
        }
        super.keyDown(with: event)
    }
}

private final class PinnedImageView: NSView {
    private let nsImage: NSImage
    private let cgImage: CGImage
    private let language: AppLanguage
    private let onOCR: () -> Void
    private let onTranslate: () -> Void
    private let onStatusMessage: ((String, Bool) -> Void)?
    private let onClose: () -> Void

    private var currentScale: CGFloat = 1.0
    private var baseSize: CGSize

    init(
        image: NSImage,
        cgImage: CGImage,
        language: AppLanguage,
        onOCR: @escaping () -> Void,
        onTranslate: @escaping () -> Void,
        onStatusMessage: ((String, Bool) -> Void)?,
        onClose: @escaping () -> Void
    ) {
        self.nsImage = image
        self.cgImage = cgImage
        self.language = language
        self.onOCR = onOCR
        self.onTranslate = onTranslate
        self.onStatusMessage = onStatusMessage
        self.onClose = onClose
        self.baseSize = image.size
        super.init(frame: NSRect(origin: .zero, size: image.size))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L10n.tr("capture.pin", language: language))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        nsImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1.0)
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            onClose()
        } else {
            super.mouseDown(with: event)
        }
    }

    override func scrollWheel(with event: NSEvent) {
        guard let window else { return }
        if event.modifierFlags.contains(.option) {
            let nextAlpha = min(1.0, max(0.25, window.alphaValue + event.scrollingDeltaY * 0.01))
            window.alphaValue = nextAlpha
            return
        }

        let delta = event.scrollingDeltaY * 0.012
        let minAllowedScale = max(0.25, max(48.0 / max(1, baseSize.width), 36.0 / max(1, baseSize.height)))
        currentScale = min(4.0, max(minAllowedScale, currentScale + delta))
        let newSize = CGSize(
            width: (baseSize.width * currentScale).rounded(),
            height: (baseSize.height * currentScale).rounded()
        )
        let oldFrame = window.frame
        let newOrigin = CGPoint(
            x: oldFrame.midX - newSize.width / 2,
            y: oldFrame.midY - newSize.height / 2
        )
        window.setFrame(CGRect(origin: newOrigin, size: newSize), display: true)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()

        let ocrItem = NSMenuItem(title: L10n.tr("pin.ocr", language: language), action: #selector(handleOCR), keyEquivalent: "")
        ocrItem.target = self
        menu.addItem(ocrItem)

        let transItem = NSMenuItem(title: L10n.tr("pin.translate", language: language), action: #selector(handleTranslate), keyEquivalent: "")
        transItem.target = self
        menu.addItem(transItem)

        menu.addItem(.separator())

        // Explicit Opacity submenu so users don't have to guess Option+Scroll
        let opacityParent = NSMenuItem(title: L10n.tr("pin.opacity", language: language), action: nil, keyEquivalent: "")
        let opacityMenu = NSMenu()
        let currentAlpha = window?.alphaValue ?? 1.0
        for pct in [100, 85, 70, 50, 30] {
            let opt = NSMenuItem(title: "\(pct)%", action: #selector(handleSetOpacity(_:)), keyEquivalent: "")
            opt.target = self
            opt.tag = pct
            if abs(currentAlpha - CGFloat(pct) / 100.0) < 0.06 {
                opt.state = .on
            }
            opacityMenu.addItem(opt)
        }
        opacityParent.submenu = opacityMenu
        menu.addItem(opacityParent)

        menu.addItem(.separator())

        let copyItem = NSMenuItem(title: L10n.tr("pin.copy", language: language), action: #selector(handleCopy), keyEquivalent: "")
        copyItem.target = self
        menu.addItem(copyItem)

        let saveItem = NSMenuItem(title: L10n.tr("pin.save", language: language), action: #selector(handleSave), keyEquivalent: "")
        saveItem.target = self
        menu.addItem(saveItem)

        menu.addItem(.separator())

        let closeItem = NSMenuItem(title: L10n.tr("pin.close", language: language), action: #selector(handleClose), keyEquivalent: "")
        closeItem.target = self
        menu.addItem(closeItem)

        return menu
    }

    @objc private func handleOCR() { onOCR() }
    @objc private func handleTranslate() { onTranslate() }
    @objc private func handleClose() { onClose() }

    @objc private func handleSetOpacity(_ sender: NSMenuItem) {
        window?.alphaValue = max(0.25, min(1.0, CGFloat(sender.tag) / 100.0))
    }

    @objc private func handleCopy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        let ok = pb.writeObjects([nsImage])
        onStatusMessage?(L10n.tr(ok ? "capture.copied" : "capture.copy_failed", language: language), !ok)
    }

    @objc private func handleSave() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Oclix-Pin-\(Int(Date().timeIntervalSince1970)).png"
        if panel.runModal() == .OK, let url = panel.url {
            let imgToEncode = cgImage
            let lang = language
            Task.detached(priority: .userInitiated) { [weak self] in
                let mutableData = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(
                    mutableData,
                    UTType.png.identifier as CFString,
                    1,
                    nil
                ) else {
                    await MainActor.run { [weak self] in
                        self?.onStatusMessage?(L10n.tr("capture.save_failed", language: lang, "PNG encoder initialization failed"), true)
                    }
                    return
                }
                CGImageDestinationAddImage(dest, imgToEncode, nil)
                guard CGImageDestinationFinalize(dest) else {
                    await MainActor.run { [weak self] in
                        self?.onStatusMessage?(L10n.tr("capture.save_failed", language: lang, "PNG encode failed"), true)
                    }
                    return
                }
                do {
                    try (mutableData as Data).write(to: url, options: .atomic)
                    await MainActor.run { [weak self] in
                        self?.onStatusMessage?(L10n.tr("capture.saved", language: lang), false)
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        self?.onStatusMessage?(L10n.tr("capture.save_failed", language: lang, error.localizedDescription), true)
                    }
                }
            }
        }
    }
}
