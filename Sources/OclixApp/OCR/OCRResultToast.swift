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
private final class ToastHostModel: ObservableObject {
    enum Content {
        case empty
        case message(text: String, style: ToastStyle)
        case ocr(
            output: OCROutput,
            detectedURLs: [URL],
            enableTranslate: Bool,
            copiedSuccessfully: Bool,
            warningMessage: String?,
            language: AppLanguage,
            onHoverChange: (Bool) -> Void,
            onEdit: () -> Void,
            onTranslate: () -> Void,
            onOpenURL: (URL) -> Void,
            onClose: () -> Void
        )
    }

    @Published var content: Content = .empty
    @Published var revision: UInt64 = 0
}

@MainActor
public final class OCRResultToastController {
    private var panel: NSPanel?
    private var hostingView: NSHostingView<ToastHostRootView>?
    private let model = ToastHostModel()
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
        dismissTask?.cancel()
        dismissTask = nil

        let detectedURLs: [URL] = promptOpenQRLinks ? output.allURLs : []
        model.content = .ocr(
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
        model.revision &+= 1

        let width: CGFloat = 440
        let estimatedHeight = estimateOCRToastHeight(
            hasWarning: !(warningMessage ?? "").isEmpty,
            hasQR: !detectedURLs.isEmpty,
            hasMultipleQR: detectedURLs.count > 1
        )
        presentReusablePanel(width: width, fallbackHeight: estimatedHeight, minHeight: 96, maxHeight: 260)
        scheduleDismiss(seconds: warningMessage != nil ? 6.5 : 5.0)
    }

    public func showMessage(_ message: String, isError: Bool = false) {
        showMessage(message, style: isError ? .error : .success)
    }

    public func showMessage(_ message: String, style: ToastStyle, duration: Double? = nil) {
        dismissTask?.cancel()
        dismissTask = nil

        model.content = .message(text: message, style: style)
        model.revision &+= 1

        let width: CGFloat = 390
        let estimatedLines = max(1, min(3, Int(ceil(Double(message.count) / 26.0))))
        let estimatedHeight = CGFloat(34 + estimatedLines * 18)
        presentReusablePanel(width: width, fallbackHeight: estimatedHeight, minHeight: 50, maxHeight: 120)

        let defaultSeconds: Double = (style == .error) ? 4.5 : 2.8
        scheduleDismiss(seconds: duration ?? defaultSeconds)
    }

    public func dismiss() {
        dismissTask?.cancel()
        dismissTask = nil
        panel?.orderOut(nil)
    }

    /// Reuses a single persistent floating `NSPanel` + `NSHostingView` across all toast notifications,
    /// completely eliminating detached `NSHostingView.layoutSubtreeIfNeeded()` calls and synchronous
    /// `NSPanel` deallocation inside SwiftUI button/hover handlers (which can trigger AppKit UAF crashes).
    private func presentReusablePanel(
        width: CGFloat,
        fallbackHeight: CGFloat,
        minHeight: CGFloat,
        maxHeight: CGFloat
    ) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let p: NSPanel
        let hosting: NSHostingView<ToastHostRootView>
        if let existingPanel = panel, let existingHosting = hostingView {
            p = existingPanel
            hosting = existingHosting
        } else {
            let initialFrame = NSRect(
                x: visible.maxX - width - 18,
                y: visible.maxY - fallbackHeight - 18,
                width: width,
                height: fallbackHeight
            )
            p = NSPanel(
                contentRect: initialFrame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            p.level = .floating
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.isReleasedWhenClosed = false
            p.hidesOnDeactivate = false
            p.allowsToolTipsWhenApplicationIsInactive = true
            p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]

            hosting = NSHostingView(rootView: ToastHostRootView(model: model))
            p.contentView = hosting
            self.panel = p
            self.hostingView = hosting
        }

        let initialHeight = min(maxHeight, max(minHeight, ceil(fallbackHeight)))
        let initialOrigin = CGPoint(x: visible.maxX - width - 18, y: visible.maxY - initialHeight - 18)
        p.setFrame(NSRect(origin: initialOrigin, size: CGSize(width: width, height: initialHeight)), display: true)
        p.orderFrontRegardless()

        // Refine panel height on the next runloop turn after SwiftUI lays out inside the attached window
        let capturedRevision = model.revision
        DispatchQueue.main.async { [weak self, weak p, weak hosting] in
            guard let self, let p, let hosting,
                  self.model.revision == capturedRevision,
                  p.isVisible else {
                return
            }
            let fitted = hosting.fittingSize
            guard fitted.height.isFinite, fitted.height > 1 else { return }
            let finalHeight = min(maxHeight, max(minHeight, ceil(fitted.height)))
            if abs(p.frame.height - finalHeight) > 2 || abs(p.frame.width - width) > 2 {
                let currentVisible = p.screen?.visibleFrame ?? visible
                let origin = CGPoint(
                    x: currentVisible.maxX - width - 18,
                    y: currentVisible.maxY - finalHeight - 18
                )
                p.setFrame(NSRect(origin: origin, size: CGSize(width: width, height: finalHeight)), display: true)
            }
        }
    }

    private func estimateOCRToastHeight(hasWarning: Bool, hasQR: Bool, hasMultipleQR: Bool) -> CGFloat {
        var h: CGFloat = 112
        if hasWarning { h += 40 }
        if hasQR { h += hasMultipleQR ? 46 : 32 }
        return min(260, max(96, h))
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

private struct ToastHostRootView: View {
    @ObservedObject var model: ToastHostModel

    var body: some View {
        Group {
            switch model.content {
            case .empty:
                Color.clear.frame(width: 1, height: 1)

            case .message(let text, let style):
                MessageToastView(message: text, style: style)

            case .ocr(
                let output,
                let detectedURLs,
                let enableTranslate,
                let copiedSuccessfully,
                let warningMessage,
                let language,
                let onHoverChange,
                let onEdit,
                let onTranslate,
                let onOpenURL,
                let onClose
            ):
                OCRToastView(
                    output: output,
                    detectedURLs: detectedURLs,
                    enableTranslate: enableTranslate,
                    copiedSuccessfully: copiedSuccessfully,
                    warningMessage: warningMessage,
                    language: language,
                    onHoverChange: onHoverChange,
                    onEdit: onEdit,
                    onTranslate: onTranslate,
                    onOpenURL: onOpenURL,
                    onClose: onClose
                )
            }
        }
    }
}

private struct MessageToastView: View {
    let message: String
    let style: ToastStyle

    private var symbolName: String {
        switch style {
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        case .error: return "exclamationmark.triangle.fill"
        }
    }

    private var iconColor: Color {
        switch style {
        case .success: return .green
        case .info: return .blue
        case .error: return .orange
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 9) {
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
