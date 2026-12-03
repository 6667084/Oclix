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
    @Published public var lineWidth: CGFloat = 3.0

    // Text tool styling (calls curated installed macOS system font families — zero 300-item Picker lag)
    @Published public var fontFamily: String = "" // "" = System Default
    @Published public var fontSize: CGFloat = 20.0
    @Published public var isUnderlined: Bool = false

    // Emoji sticker styling
    @Published public var selectedEmoji: String = "👍"
    @Published public var emojiSize: CGFloat = 36.0

    // Mosaic styling
    @Published public var mosaicStyle: MosaicStyle = .pixelate
    @Published public var mosaicBlockSize: CGFloat = 14.0

    // Sequence number counter
    @Published public var nextSequenceNumber: Int = 1

    public let systemFontFamilies: [String]

    /// Cached once per process so starting screenshot capture or toggling the Text tool never enumerates
    /// 300+ system fonts synchronously on the main thread.
    private static let cachedCuratedFontFamilies: [String] = {
        let installed = Set(NSFontManager.shared.availableFontFamilies)
        let preferredOrder = [
            "PingFang SC",
            "Hiragino Sans GB",
            "Songti SC",
            "Kaiti SC",
            "Heiti SC",
            "Helvetica Neue",
            "Avenir Next",
            "Arial",
            "Georgia",
            "Times New Roman",
            "Menlo",
            "Monaco",
            "Courier New",
            "Optima",
            "Futura",
            "Verdana",
            "Trebuchet MS",
            "Marker Felt",
            "Chalkboard SE"
        ]
        var result = preferredOrder.filter { installed.contains($0) }
        if result.isEmpty {
            result = installed.sorted().prefix(20).map { $0 }
        }
        return result
    }()

    public init(activeTool: AnnotationTool = .none, canUndo: Bool = false) {
        self.activeTool = activeTool
        self.canUndo = canUndo
        self.systemFontFamilies = Self.cachedCuratedFontFamilies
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
        VStack(alignment: .center, spacing: 6) {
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

    private var primaryToolbarRow: some View {
        HStack(spacing: 4) {
            toolButton(tool: .rectangle, symbol: "rectangle", help: L10n.tr("capture.rect", language: language))
            toolButton(tool: .ellipse, symbol: "circle", help: L10n.tr("capture.ellipse", language: language))
            toolButton(tool: .arrow, symbol: "arrow.up.right", help: L10n.tr("capture.arrow", language: language))
            toolButton(tool: .line, symbol: "line.diagonal", help: L10n.tr("capture.line", language: language))
            toolButton(tool: .pen, symbol: "pencil.tip", help: L10n.tr("capture.pen", language: language))
            toolButton(tool: .highlighter, symbol: "highlighter", help: L10n.tr("capture.highlighter", language: language))
            toolButton(tool: .number, symbol: "1.circle", help: L10n.tr("capture.number", language: language))
            toolButton(tool: .text, symbol: "textformat", help: L10n.tr("capture.text", language: language))
            toolButton(tool: .emoji, symbol: "face.smiling", help: L10n.tr("capture.emoji", language: language))
            toolButton(tool: .mosaic, symbol: "checkerboard.rectangle", help: L10n.tr("capture.mosaic", language: language))

            Divider().frame(height: 20).padding(.horizontal, 2)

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

            Divider().frame(height: 20).padding(.horizontal, 2)

            // Compact icon-only OCR & Translate triggers (dedicated shortcuts already exist for both)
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
            iconButton(symbol: "doc.on.doc", help: L10n.tr("capture.copy", language: language), action: onCopy)
            iconButton(symbol: "square.and.arrow.down", help: L10n.tr("capture.save", language: language), action: onSave)
            iconButton(symbol: "xmark", help: L10n.tr("capture.cancel", language: language), tint: .secondary, action: onCancel)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
    }

    private var secondaryOptionsCard: some View {
        secondaryOptionsBar
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
    }

    @ViewBuilder
    private var secondaryOptionsBar: some View {
        switch state.activeTool {
        case .none:
            EmptyView()

        case .rectangle, .ellipse, .arrow, .line, .pen, .highlighter, .number:
            HStack(spacing: 10) {
                lineWidthPicker
                Divider().frame(height: 16)
                colorSwatches
            }

        case .text:
            HStack(spacing: 8) {
                // System font family selector
                Picker("", selection: Binding(
                    get: { state.fontFamily },
                    set: { val in
                        state.fontFamily = val
                        onStyleChanged()
                    }
                )) {
                    Text(L10n.tr("capture.font.system", language: language)).tag("")
                    ForEach(state.systemFontFamilies, id: \.self) { fam in
                        Text(fam).tag(fam)
                    }
                }
                .labelsHidden()
                .frame(width: 150)
                .controlSize(.small)
                .help(L10n.tr("capture.font.family", language: language))

                // Font size stepper
                HStack(spacing: 3) {
                    Button {
                        state.fontSize = max(10, state.fontSize - 2)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Text("\(Int(state.fontSize))")
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .frame(minWidth: 24)

                    Button {
                        state.fontSize = min(96, state.fontSize + 2)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .bold))
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .help(L10n.tr("capture.font.size", language: language))

                // Underline toggle
                Button {
                    state.isUnderlined.toggle()
                    onStyleChanged()
                } label: {
                    Image(systemName: "underline")
                        .font(.system(size: 12.5, weight: .semibold))
                        .frame(width: 24, height: 22)
                        .background(
                            state.isUnderlined ? Color.accentColor.opacity(0.24) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .foregroundStyle(state.isUnderlined ? Color.accentColor : Color.primary)
                }
                .buttonStyle(.plain)
                .help(L10n.tr("capture.font.underline", language: language))

                Divider().frame(height: 16)
                colorSwatches
            }

        case .emoji:
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(AnnotationRenderer.emojiPresets, id: \.self) { emoji in
                            let selected = state.selectedEmoji == emoji
                            Button {
                                state.selectedEmoji = emoji
                                onStyleChanged()
                            } label: {
                                Text(emoji)
                                    .font(.system(size: 16))
                                    .frame(width: 26, height: 24)
                                    .background(
                                        selected ? Color.accentColor.opacity(0.24) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxWidth: 340)

                Divider().frame(height: 16)

                HStack(spacing: 3) {
                    Button {
                        state.emojiSize = max(18, state.emojiSize - 6)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "minus").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)

                    Text("\(Int(state.emojiSize))")
                        .font(.system(size: 11, design: .monospaced))
                        .frame(minWidth: 22)

                    Button {
                        state.emojiSize = min(96, state.emojiSize + 6)
                        onStyleChanged()
                    } label: {
                        Image(systemName: "plus").font(.system(size: 10, weight: .bold)).frame(width: 18, height: 18)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

        case .mosaic:
            HStack(spacing: 10) {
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
                .controlSize(.small)
                .frame(width: 220)

                if state.mosaicStyle != .solidPrivacy {
                    Divider().frame(height: 16)
                    HStack(spacing: 6) {
                        ForEach([(8.0, 6.0), (14.0, 9.0), (22.0, 12.0)], id: \.0) { sizeVal, dotDim in
                            let selected = abs(state.mosaicBlockSize - sizeVal) < 0.5
                            Button {
                                state.mosaicBlockSize = sizeVal
                                onStyleChanged()
                            } label: {
                                Circle()
                                    .fill(selected ? Color.accentColor : Color.secondary.opacity(0.6))
                                    .frame(width: dotDim, height: dotDim)
                                    .frame(width: 20, height: 20)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }

    private var lineWidthPicker: some View {
        HStack(spacing: 4) {
            ForEach([(2.0, 5.0), (3.5, 8.0), (6.0, 11.0)], id: \.0) { widthVal, dotDim in
                let selected = abs(state.lineWidth - widthVal) < 0.6
                Button {
                    state.lineWidth = widthVal
                    onStyleChanged()
                } label: {
                    Circle()
                        .fill(selected ? Color.accentColor : Color.secondary.opacity(0.65))
                        .frame(width: dotDim, height: dotDim)
                        .frame(width: 20, height: 20)
                        .background(
                            selected ? Color.accentColor.opacity(0.16) : Color.clear,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private var colorSwatches: some View {
        HStack(spacing: 5) {
            ForEach(AnnotationRenderer.colorPresets, id: \.self) { hex in
                let selected = state.strokeHex.uppercased() == hex.uppercased()
                Button {
                    state.strokeHex = hex
                    onStyleChanged()
                } label: {
                    Circle()
                        .fill(Color(nsColor: AnnotationRenderer.color(fromHex: hex)))
                        .frame(width: 14, height: 14)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    selected ? Color.accentColor : Color.primary.opacity(0.28),
                                    lineWidth: selected ? 2.2 : 1.0
                                )
                        )
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func tintedIconActionButton(symbol: String, help: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 26, height: 26)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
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
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .background(
                    isSelected ? Color.accentColor.opacity(0.22) : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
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
                .font(.system(size: 13, weight: .medium))
                .frame(width: 26, height: 26)
                .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : tint)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }
}
