import AppKit
import OclixCore
import SwiftUI

@MainActor
public final class CaptureToolbarState: ObservableObject {
    @Published public var activeTool: AnnotationTool = .none
    @Published public var canUndo: Bool = false
    @Published public var canRedo: Bool = false
    /// Controls whether the contextual tool options bar opens above or below the primary row so
    /// clicking annotation tools never shifts the primary row out from under the cursor.
    @Published public var secondaryBarAbovePrimary: Bool = false

    // Shared annotation styling
    @Published public var strokeHex: String = "#FF3B30"
    @Published public var lineWidth: CGFloat = 3.5

    // Text tool styling (clean WeChat-style size + color, no bloated font/format clutter)
    @Published public var fontFamily: String = "" // System font
    @Published public var fontSize: CGFloat = 22.0
    @Published public var isUnderlined: Bool = false

    // Emoji sticker styling
    @Published public var selectedEmoji: String = "👍"
    @Published public var emojiSize: CGFloat = 42.0

    // Mosaic styling
    @Published public var mosaicStyle: MosaicStyle = .pixelate
    @Published public var mosaicBlockSize: CGFloat = 14.0

    // Sequence number counter
    @Published public var nextSequenceNumber: Int = 1

    public init(activeTool: AnnotationTool = .none, canUndo: Bool = false) {
        self.activeTool = activeTool
        self.canUndo = canUndo
    }
}

public struct CaptureToolbarView: View {
    public let language: AppLanguage
    public let enableOCR: Bool
    public let enableTranslate: Bool
    public let enableScrollCapture: Bool
    @ObservedObject public var state: CaptureToolbarState
    public let onToolSelected: (AnnotationTool) -> Void
    public let onStyleChanged: () -> Void
    public let onScrollCapture: () -> Void
    public let onOCR: () -> Void
    public let onTranslate: () -> Void
    public let onUndo: () -> Void
    public let onRedo: () -> Void
    public let onPin: () -> Void
    public let onCopy: () -> Void
    public let onSave: () -> Void
    public let onCancel: () -> Void

    private static let textSizePresets: [(key: String, size: CGFloat)] = [
        ("capture.text.size.small", 16.0),
        ("capture.text.size.medium", 22.0),
        ("capture.text.size.large", 30.0),
        ("capture.text.size.xlarge", 42.0)
    ]

    public init(
        language: AppLanguage,
        enableOCR: Bool = true,
        enableTranslate: Bool = true,
        enableScrollCapture: Bool = true,
        state: CaptureToolbarState,
        onToolSelected: @escaping (AnnotationTool) -> Void,
        onStyleChanged: @escaping () -> Void = {},
        onScrollCapture: @escaping () -> Void = {},
        onOCR: @escaping () -> Void,
        onTranslate: @escaping () -> Void,
        onUndo: @escaping () -> Void,
        onRedo: @escaping () -> Void = {},
        onPin: @escaping () -> Void,
        onCopy: @escaping () -> Void,
        onSave: @escaping () -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.language = language
        self.enableOCR = enableOCR
        self.enableTranslate = enableTranslate
        self.enableScrollCapture = enableScrollCapture
        self.state = state
        self.onToolSelected = onToolSelected
        self.onStyleChanged = onStyleChanged
        self.onScrollCapture = onScrollCapture
        self.onOCR = onOCR
        self.onTranslate = onTranslate
        self.onUndo = onUndo
        self.onRedo = onRedo
        self.onPin = onPin
        self.onCopy = onCopy
        self.onSave = onSave
        self.onCancel = onCancel
    }

    public var body: some View {
        VStack(alignment: .center, spacing: 8) {
            if state.secondaryBarAbovePrimary && state.activeTool != .none {
                secondaryOptionsCard
            }

            primaryToolbarRow

            if !state.secondaryBarAbovePrimary && state.activeTool != .none {
                secondaryOptionsCard
            }
        }
        .fixedSize(horizontal: true, vertical: true)
        .padding(14)
    }

    // WeChat-inspired spacious, high-clarity screenshot toolbar (36x34pt touch/click targets, 17pt symbols)
    private var primaryToolbarRow: some View {
        HStack(spacing: 5) {
            toolButton(tool: .rectangle, symbol: "rectangle", help: L10n.tr("capture.rect", language: language))
            toolButton(tool: .ellipse, symbol: "circle", help: L10n.tr("capture.ellipse", language: language))
            toolButton(tool: .arrow, symbol: "arrow.up.right", help: L10n.tr("capture.arrow", language: language))
            toolButton(tool: .line, symbol: "line.diagonal", help: L10n.tr("capture.line", language: language))
            toolButton(tool: .pen, symbol: "pencil.tip", help: L10n.tr("capture.pen", language: language))
            toolButton(tool: .mosaic, symbol: "checkerboard.rectangle", help: L10n.tr("capture.mosaic", language: language))
            textToolButton
            toolButton(tool: .emoji, symbol: "face.smiling", help: L10n.tr("capture.emoji", language: language))
            toolButton(tool: .number, symbol: "1.circle", help: L10n.tr("capture.number", language: language))
            toolButton(tool: .highlighter, symbol: "highlighter", help: L10n.tr("capture.highlighter", language: language))

            Divider().frame(height: 24).padding(.horizontal, 3)

            if enableScrollCapture {
                iconButton(
                    symbol: "arrow.up.and.down.text.horizontal",
                    help: L10n.tr("capture.scroll", language: language),
                    action: onScrollCapture
                )
            }

            iconButton(
                symbol: "arrow.uturn.backward",
                help: L10n.tr("capture.undo", language: language),
                disabled: !state.canUndo,
                action: onUndo
            )
            iconButton(
                symbol: "arrow.uturn.forward",
                help: L10n.tr("capture.redo", language: language),
                disabled: !state.canRedo,
                action: onRedo
            )

            Divider().frame(height: 24).padding(.horizontal, 3)

            // Compact enlarged icon-only OCR & Translate triggers
            if enableOCR {
                tintedIconActionButton(
                    symbol: "text.viewfinder",
                    help: L10n.tr("capture.ocr", language: language),
                    tint: Color(nsColor: .systemBlue),
                    action: onOCR
                )
            }
            if enableTranslate {
                tintedIconActionButton(
                    symbol: "translate",
                    help: L10n.tr("capture.translate", language: language),
                    tint: Color(red: 0.13, green: 0.56, blue: 0.28),
                    action: onTranslate
                )
            }

            iconButton(symbol: "pin", help: L10n.tr("capture.pin", language: language), action: onPin)
            iconButton(symbol: "square.and.arrow.down", help: L10n.tr("capture.save", language: language), action: onSave)
            iconButton(symbol: "xmark", help: L10n.tr("capture.cancel", language: language), tint: .secondary, action: onCancel)

            // WeChat-style prominent green Done / Copy checkmark button
            Button(action: onCopy) {
                Image(systemName: "checkmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 40, height: 34)
                    .background(Color(red: 0.03, green: 0.76, blue: 0.38), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(L10n.tr("capture.done_copy", language: language))
            .accessibilityLabel(L10n.tr("capture.done_copy", language: language))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
    }

    private var secondaryOptionsCard: some View {
        secondaryOptionsBar
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.20), radius: 8, y: 3)
    }

    @ViewBuilder
    private var secondaryOptionsBar: some View {
        switch state.activeTool {
        case .none:
            EmptyView()

        case .rectangle, .ellipse, .arrow, .line, .pen, .highlighter:
            HStack(spacing: 12) {
                lineWidthPicker
                Divider().frame(height: 22)
                colorSwatches
            }

        case .number:
            colorSwatches

        case .text:
            // Clean WeChat-style text annotation bar: size presets + fine +/- stepper + large color swatches
            HStack(spacing: 10) {
                HStack(spacing: 4) {
                    ForEach(Self.textSizePresets, id: \.size) { preset in
                        let selected = abs(state.fontSize - preset.size) < 2.0
                        Button {
                            state.fontSize = preset.size
                            onStyleChanged()
                        } label: {
                            Text(L10n.tr(preset.key, language: language))
                                .font(.system(size: 13, weight: selected ? .semibold : .medium))
                                .padding(.horizontal, 9)
                                .frame(height: 28)
                                .background(
                                    selected ? Color.accentColor.opacity(0.22) : Color.primary.opacity(0.06),
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                HStack(spacing: 4) {
                    Button {
                        state.fontSize = max(10, state.fontSize - 2)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Text("\(Int(state.fontSize))")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .frame(minWidth: 28)

                    Button {
                        state.fontSize = min(128, state.fontSize + 2)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 12, weight: .bold))
                            .frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .help(L10n.tr("capture.font.size", language: language))

                Divider().frame(height: 22)
                colorSwatches
            }

        case .emoji:
            HStack(spacing: 10) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(AnnotationRenderer.emojiPresets, id: \.self) { emoji in
                            let selected = state.selectedEmoji == emoji
                            Button {
                                state.selectedEmoji = emoji
                                onStyleChanged()
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 22))
                                    .frame(width: 34, height: 32)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.24) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: 440)

                Divider().frame(height: 22)

                HStack(spacing: 4) {
                    Button {
                        state.emojiSize = max(18, state.emojiSize - 6)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "minus").font(.system(size: 12, weight: .bold)).frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Text("\(Int(state.emojiSize))")
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .frame(minWidth: 28)

                    Button {
                        state.emojiSize = min(180, state.emojiSize + 6)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "plus").font(.system(size: 12, weight: .bold)).frame(width: 24, height: 24)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

        case .mosaic:
            HStack(spacing: 12) {
                Picker("", selection: Binding(
                    get: { state.mosaicStyle },
                    set: { val in
                        state.mosaicStyle = val
                        onStyleChanged()
                    }
                )) {
                    Text(L10n.tr("capture.mosaic.pixelate", language: language)).tag(MosaicStyle.pixelate)
                    Text(L10n.tr("capture.mosaic.blur", language: language)).tag(MosaicStyle.blur)
                    Text(L10n.tr("capture.mosaic.solid", language: language)).tag(MosaicStyle.solidPrivacy)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.regular)
                .frame(width: 260)

                if state.mosaicStyle != .solidPrivacy {
                    Divider().frame(height: 22)
                    HStack(spacing: 6) {
                        ForEach([(8.0, 8.0), (14.0, 12.0), (22.0, 16.0)], id: \.0) { sizeVal, dotDim in
                            let selected = abs(state.mosaicBlockSize - sizeVal) < 0.5
                            Button {
                                state.mosaicBlockSize = sizeVal
                                onStyleChanged()
                            } label: {
                                Circle()
                                    .fill(selected ? Color.accentColor : Color.secondary.opacity(0.65))
                                    .frame(width: dotDim, height: dotDim)
                                    .frame(width: 28, height: 28)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.18) : Color.clear,
                                        in: Circle()
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var textToolButton: some View {
        let isSelected = state.activeTool == .text
        let help = L10n.tr("capture.text", language: language)
        return Button {
            let next: AnnotationTool = isSelected ? .none : .text
            state.activeTool = next
            onToolSelected(next)
        } label: {
            Text("T")
                .font(.system(size: 18, weight: .bold, design: .serif))
                .frame(width: 34, height: 34)
                .background(
                    isSelected ? Color.accentColor.opacity(0.22) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.45), lineWidth: 1.3)
                        .padding(6)
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private var lineWidthPicker: some View {
        HStack(spacing: 6) {
            ForEach([(2.0, 7.0), (3.5, 11.0), (6.0, 15.0)], id: \.0) { widthVal, dotDim in
                let selected = abs(state.lineWidth - widthVal) < 0.6
                Button {
                    state.lineWidth = widthVal
                    onStyleChanged()
                } label: {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.secondary.opacity(0.68))
                        .frame(width: dotDim, height: dotDim)
                        .frame(width: 28, height: 28)
                        .background(
                            selected ? Color.accentColor.opacity(0.18) : Color.clear,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var colorSwatches: some View {
        HStack(spacing: 6) {
            ForEach(AnnotationRenderer.colorPresets, id: \.self) { hex in
                let selected = state.strokeHex.uppercased() == hex.uppercased()
                Button {
                    state.strokeHex = hex
                    onStyleChanged()
                } label: {
                    Circle()
                        .fill(Color(nsColor: AnnotationRenderer.color(fromHex: hex)))
                        .frame(width: 20, height: 20)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    selected ? Color.accentColor : Color.primary.opacity(0.32),
                                    lineWidth: selected ? 2.6 : 1.0
                                )
                        )
                        .frame(width: 28, height: 28)
                        .background(
                            selected ? Color.accentColor.opacity(0.14) : Color.clear,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tintedIconActionButton(symbol: String, help: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 34, height: 34)
                .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func toolButton(tool: AnnotationTool, symbol: String, help: String) -> some View {
        let isSelected = state.activeTool == tool
        return Button {
            let next: AnnotationTool = isSelected ? .none : tool
            state.activeTool = next
            onToolSelected(next)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 34, height: 34)
                .background(
                    isSelected ? Color.accentColor.opacity(0.22) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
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
                .font(.system(size: 17, weight: .medium))
                .frame(width: 34, height: 34)
                .foregroundStyle(disabled ? Color.secondary.opacity(0.38) : tint)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }
}
