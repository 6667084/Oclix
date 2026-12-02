import OclixCore
import SwiftUI

public struct CaptureToolbarView: View {
    public let language: AppLanguage
    public let enableOCR: Bool
    public let enableTranslate: Bool
    @Binding public var activeTool: AnnotationTool
    public let canUndo: Bool
    public let onOCR: () -> Void
    public let onTranslate: () -> Void
    public let onUndo: () -> Void
    public let onPin: () -> Void
    public let onCopy: () -> Void
    public let onSave: () -> Void
    public let onCancel: () -> Void

    public init(
        language: AppLanguage,
        enableOCR: Bool = true,
        enableTranslate: Bool = true,
        activeTool: Binding<AnnotationTool>,
        canUndo: Bool,
        onOCR: @escaping () -> Void,
        onTranslate: @escaping () -> Void,
        onUndo: @escaping () -> Void,
        onPin: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.language = language
        self.enableOCR = enableOCR
        self.enableTranslate = enableTranslate
        self._activeTool = activeTool
        self.canUndo = canUndo
        self.onOCR = onOCR
        self.onTranslate = onTranslate
        self.onUndo = onUndo
        self.onPin = onPin
        self.onCopy = onCopy
        self.onSave = onSave
        self.onCancel = onCancel
    }

    public var body: some View {
        HStack(spacing: 6) {
            if enableOCR {
                primaryActionButton(
                    title: L10n.tr("capture.ocr", language: language),
                    symbol: "text.viewfinder",
                    tint: .blue,
                    action: onOCR
                )
            }
            if enableTranslate {
                primaryActionButton(
                    title: L10n.tr("capture.translate", language: language),
                    symbol: "translate",
                    tint: .green,
                    action: onTranslate
                )
            }

            if enableOCR || enableTranslate {
                Divider().frame(height: 20)
            }

            toolButton(
                tool: .rectangle,
                symbol: "rectangle",
                help: L10n.tr("capture.rect", language: language)
            )
            toolButton(
                tool: .arrow,
                symbol: "arrow.up.right",
                help: L10n.tr("capture.arrow", language: language)
            )
            toolButton(
                tool: .mosaic,
                symbol: "checkerboard.rectangle",
                help: L10n.tr("capture.mosaic", language: language)
            )

            iconButton(
                symbol: "arrow.uturn.backward",
                help: L10n.tr("capture.undo", language: language),
                disabled: !canUndo,
                action: onUndo
            )

            Divider().frame(height: 20)

            iconButton(
                symbol: "pin",
                help: L10n.tr("capture.pin", language: language),
                action: onPin
            )
            iconButton(
                symbol: "doc.on.doc",
                help: L10n.tr("capture.copy", language: language),
                action: onCopy
            )
            iconButton(
                symbol: "square.and.arrow.down",
                help: L10n.tr("capture.save", language: language),
                action: onSave
            )
            iconButton(
                symbol: "xmark",
                help: L10n.tr("capture.cancel", language: language),
                tint: .secondary,
                action: onCancel
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.28), radius: 14, y: 6)
    }

    private func primaryActionButton(title: String, symbol: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(tint, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func toolButton(tool: AnnotationTool, symbol: String, help: String) -> some View {
        let isSelected = activeTool == tool
        return Button {
            activeTool = isSelected ? .none : tool
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 26)
                .background(
                    isSelected ? Color.accentColor.opacity(0.22) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func iconButton(
        symbol: String,
        help: String,
        tint: Color = .primary,
        disabled: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 26)
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : tint)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}
