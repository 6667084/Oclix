import AppKit
import Foundation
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
        onTranslate: @escaping (CGImage, CGRect) -> Void
    ) {
        let id = UUID()
        let nsImage = NSImage(cgImage: image, size: initialRect.size)
        let frame = CGRect(
            x: initialRect.origin.x,
            y: initialRect.origin.y,
            width: max(80, initialRect.width),
            height: max(60, initialRect.height)
        )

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
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = PinnedImageView(
            image: nsImage,
            cgImage: image,
            language: language,
            onOCR: { onOCR(image) },
            onTranslate: { [weak window] in
                let rect = window?.frame ?? frame
                onTranslate(image, rect)
            },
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
        }
    }

    public func closeAll() {
        for (_, win) in windows {
            win.orderOut(nil)
        }
        windows.removeAll()
    }
}

private final class PinWindow: NSPanel {
    override var canBecomeKey: Bool { true }
}

private final class PinnedImageView: NSView {
    private let nsImage: NSImage
    private let cgImage: CGImage
    private let language: AppLanguage
    private let onOCR: () -> Void
    private let onTranslate: () -> Void
    private let onClose: () -> Void

    private var currentScale: CGFloat = 1.0
    private var baseSize: CGSize

    init(
        image: NSImage,
        cgImage: CGImage,
        language: AppLanguage,
        onOCR: @escaping () -> Void,
        onTranslate: @escaping () -> Void,
        onClose: @escaping () -> Void
    ) {
        self.nsImage = image
        self.cgImage = cgImage
        self.language = language
        self.onOCR = onOCR
        self.onTranslate = onTranslate
        self.onClose = onClose
        self.baseSize = image.size
        super.init(frame: NSRect(origin: .zero, size: image.size))
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        layer?.borderWidth = 1.5
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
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
        currentScale = min(4.0, max(0.25, currentScale + delta))
        let newSize = CGSize(width: max(60, baseSize.width * currentScale), height: max(40, baseSize.height * currentScale))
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

    @objc private func handleCopy() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage])
    }

    @objc private func handleSave() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "Oclix-Pin-\(Int(Date().timeIntervalSince1970)).png"
        if panel.runModal() == .OK, let url = panel.url {
            let rep = NSBitmapImageRep(cgImage: cgImage)
            if let data = rep.representation(using: .png, properties: [:]) {
                try? data.write(to: url)
            }
        }
    }
}
