import AppKit
import Foundation
import OclixCore
import SwiftUI

@MainActor
public final class OCRResultToastController {
    private var panel: NSPanel?
    private var dismissTask: Task<Void, Never>?

    public init() {}

    public func show(
        output: OCROutput,
        language: AppLanguage,
        onEdit: @escaping () -> Void,
        onTranslate: @escaping () -> Void,
        onOpenURL: @escaping (URL) -> Void
    ) {
        dismiss()

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 390
        let height: CGFloat = 94
        let origin = CGPoint(x: visible.maxX - width - 18, y: visible.maxY - height - 18)

        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: CGSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

        let view = OCRToastView(
            output: output,
            language: language,
            onHoverChange: { [weak self] hovering in
                if hovering {
                    self?.dismissTask?.cancel()
                } else {
                    self?.scheduleDismiss()
                }
            },
            onEdit: { [weak self] in
                self?.dismiss()
                onEdit()
            },
            onTranslate: { [weak self] in
                self?.dismiss()
                onTranslate()
            },
            onOpenURL: { [weak self] url in
                self?.dismiss()
                onOpenURL(url)
            },
            onClose: { [weak self] in
                self?.dismiss()
            }
        )

        p.contentView = NSHostingView(rootView: view)
        p.orderFrontRegardless()
        self.panel = p
        scheduleDismiss()
    }

    public func showMessage(_ message: String) {
        dismiss()
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 320
        let height: CGFloat = 52
        let origin = CGPoint(x: visible.maxX - width - 18, y: visible.maxY - height - 18)

        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: CGSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .floating
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = NSHostingView(rootView:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(message).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        )
        p.orderFrontRegardless()
        self.panel = p
        scheduleDismiss(seconds: 2.5)
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func scheduleDismiss(seconds: Double = 5.0) {
        dismissTask?.cancel()
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dismiss()
        }
    }
}

private struct OCRToastView: View {
    let output: OCROutput
    let language: AppLanguage
    let onHoverChange: (Bool) -> Void
    let onEdit: () -> Void
    let onTranslate: () -> Void
    let onOpenURL: (URL) -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: output.barcodes.isEmpty ? "text.viewfinder" : "qrcode.viewfinder")
                    .foregroundStyle(.blue)
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.tr("ocr.copied_badge", language: language, output.formattedText.count))
                    .font(.system(size: 12.5, weight: .semibold))
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Text(output.formattedText.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)

            HStack(spacing: 8) {
                Button(action: onEdit) {
                    Label(L10n.tr("ocr.open_editor", language: language), systemImage: "square.and.pencil")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: onTranslate) {
                    Label(L10n.tr("ocr.send_translate", language: language), systemImage: "translate")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let url = output.primaryURL {
                    Button {
                        onOpenURL(url)
                    } label: {
                        Label(L10n.tr("ocr.open_url", language: language), systemImage: "safari")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .onHover(perform: onHoverChange)
    }
}
