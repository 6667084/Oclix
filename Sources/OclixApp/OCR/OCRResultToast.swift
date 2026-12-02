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
        promptOpenQRLinks: Bool,
        enableTranslate: Bool,
        onEdit: @escaping () -> Void,
        onTranslate: @escaping () -> Void,
        onOpenURL: @escaping (URL) -> Void
    ) {
        dismiss()

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let detectedURLs: [URL] = promptOpenQRLinks ? output.allURLs : []
        let detectedURL: URL? = detectedURLs.first
        let width: CGFloat = 430
        let height: CGFloat = detectedURL != nil ? 130 : 96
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
            detectedURLs: detectedURLs,
            enableTranslate: enableTranslate,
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

    public func showMessage(_ message: String, isError: Bool = false) {
        dismiss()
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = 360
        let height: CGFloat = 56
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
                Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(isError ? .orange : .green)
                Text(message)
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))
        )
        p.orderFrontRegardless()
        self.panel = p
        scheduleDismiss(seconds: isError ? 4.2 : 2.6)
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
    let detectedURLs: [URL]
    let enableTranslate: Bool
    let language: AppLanguage
    let onHoverChange: (Bool) -> Void
    let onEdit: () -> Void
    let onTranslate: () -> Void
    let onOpenURL: (URL) -> Void
    let onClose: () -> Void

    private var detectedURL: URL? { detectedURLs.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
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

            if let url = detectedURL {
                // Explicitly reveal the full target URL (wrapping up to 2 lines + tooltip) and multi-QR count
                VStack(alignment: .leading, spacing: 2) {
                    if detectedURLs.count > 1 {
                        Text(L10n.tr("ocr.qr_count_badge", language: language, detectedURLs.count))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(L10n.tr("ocr.qr_detected", language: language, url.absoluteString))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.blue)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .help(detectedURLs.map(\.absoluteString).joined(separator: "\n"))
                }
            }

            HStack(spacing: 8) {
                Button(action: onEdit) {
                    Label(L10n.tr("ocr.open_editor", language: language), systemImage: "square.and.pencil")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                if enableTranslate {
                    Button(action: onTranslate) {
                        Label(L10n.tr("ocr.send_translate", language: language), systemImage: "translate")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if let url = detectedURL {
                    Button {
                        onOpenURL(url)
                    } label: {
                        Label(L10n.tr("ocr.open_url", language: language), systemImage: "safari")
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help(url.absoluteString)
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
