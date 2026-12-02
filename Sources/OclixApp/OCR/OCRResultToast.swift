import AppKit
import Foundation
import OclixCore
import SwiftUI

public enum ToastStyle: Sendable {
    case success
    case info
    case error
}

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
        copiedSuccessfully: Bool = true,
        warningMessage: String? = nil,
        onEdit: @escaping () -> Void,
        onTranslate: @escaping () -> Void,
        onOpenURL: @escaping (URL) -> Void
    ) {
        dismiss()

        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let detectedURLs: [URL] = promptOpenQRLinks ? output.allURLs : []

        let view = OCRToastView(
            output: output,
            detectedURLs: detectedURLs,
            enableTranslate: enableTranslate,
            copiedSuccessfully: copiedSuccessfully,
            warningMessage: warningMessage,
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

        let hosting = NSHostingView(rootView: view)
        let width: CGFloat = 440
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 400)
        hosting.layoutSubtreeIfNeeded()
        let fitted = hosting.fittingSize
        let height = min(260, max(96, ceil(fitted.height)))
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
        p.allowsToolTipsWhenApplicationIsInactive = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = hosting
        p.orderFrontRegardless()
        self.panel = p
        scheduleDismiss(seconds: warningMessage != nil ? 6.5 : 5.0)
    }

    public func showMessage(_ message: String, isError: Bool = false) {
        showMessage(message, style: isError ? .error : .success)
    }

    public func showMessage(_ message: String, style: ToastStyle, duration: Double? = nil) {
        dismiss()
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let symbolName: String
        let iconColor: Color
        switch style {
        case .success:
            symbolName = "checkmark.circle.fill"
            iconColor = .green
        case .info:
            symbolName = "info.circle.fill"
            iconColor = .blue
        case .error:
            symbolName = "exclamationmark.triangle.fill"
            iconColor = .orange
        }

        let content = HStack(alignment: .center, spacing: 9) {
            Image(systemName: symbolName)
                .foregroundStyle(iconColor)
                .font(.system(size: 14, weight: .semibold))
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(width: 390, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.12)))

        let hosting = NSHostingView(rootView: content)
        hosting.frame = NSRect(x: 0, y: 0, width: 390, height: 140)
        hosting.layoutSubtreeIfNeeded()
        let height = min(120, max(50, ceil(hosting.fittingSize.height)))
        let width: CGFloat = 390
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
        p.allowsToolTipsWhenApplicationIsInactive = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = hosting
        p.orderFrontRegardless()
        self.panel = p
        let defaultSeconds: Double = (style == .error) ? 4.5 : 2.8
        scheduleDismiss(seconds: duration ?? defaultSeconds)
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
    let copiedSuccessfully: Bool
    let warningMessage: String?
    let language: AppLanguage
    let onHoverChange: (Bool) -> Void
    let onEdit: () -> Void
    let onTranslate: () -> Void
    let onOpenURL: (URL) -> Void
    let onClose: () -> Void

    private var detectedURL: URL? { detectedURLs.first }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: copiedSuccessfully ? (output.barcodes.isEmpty ? "text.viewfinder" : "qrcode.viewfinder") : "exclamationmark.triangle.fill")
                    .foregroundStyle(copiedSuccessfully ? Color.accentColor : Color.orange)
                    .font(.system(size: 14, weight: .semibold))
                Text(
                    copiedSuccessfully
                        ? L10n.tr("ocr.copied_badge", language: language, output.formattedText.count)
                        : L10n.tr("ocr.copy_failed", language: language)
                )
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                Spacer()
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("ocr.close", language: language))
                .help(L10n.tr("ocr.close", language: language))
            }

            Text(output.formattedText.replacingOccurrences(of: "\n", with: " "))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)

            if let warn = warningMessage, !warn.isEmpty {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: 11))
                    Text(warn)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
            }

            if let url = detectedURL {
                VStack(alignment: .leading, spacing: 2) {
                    if detectedURLs.count > 1 {
                        Text(L10n.tr("ocr.qr_count_badge", language: language, detectedURLs.count))
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(L10n.tr("ocr.qr_detected", language: language, url.absoluteString))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(Color.accentColor)
                        .lineLimit(2)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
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
        .frame(width: 440, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .onHover(perform: onHoverChange)
    }
}
