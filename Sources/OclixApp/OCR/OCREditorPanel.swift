import AppKit
import Foundation
import OclixCore
import SwiftUI

@MainActor
public final class OCREditorPanelController {
    private var panel: NSPanel?

    public init() {}

    public func present(
        output: OCROutput,
        initialMode: TextFormattingMode,
        normalizeCJKSpacing: Bool,
        language: AppLanguage,
        onTranslate: @escaping (String) -> Void
    ) {
        panel?.orderOut(nil)

        let width: CGFloat = 520
        let height: CGFloat = 340
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let origin = CGPoint(x: visible.midX - width / 2, y: visible.midY - height / 2)

        let p = NSPanel(
            contentRect: NSRect(origin: origin, size: CGSize(width: width, height: height)),
            styleMask: [.titled, .closable, .resizable, .utilityWindow],
            backing: .buffered,
            defer: false
        )
        p.title = "Oclix OCR"
        p.level = .floating
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let view = OCREditorView(
            rawText: output.rawText,
            initialFormatted: output.formattedText,
            initialMode: initialMode,
            normalizeCJKSpacing: normalizeCJKSpacing,
            primaryURL: output.primaryURL,
            language: language,
            onTranslate: { text in
                onTranslate(text)
            },
            onClose: { [weak self] in
                self?.panel?.orderOut(nil)
            }
        )
        p.contentView = NSHostingView(rootView: view)
        p.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.panel = p
    }
}

private struct OCREditorView: View {
    let rawText: String
    let normalizeCJKSpacing: Bool
    let primaryURL: URL?
    let language: AppLanguage
    let onTranslate: (String) -> Void
    let onClose: () -> Void

    @State private var text: String
    @State private var formattingMode: TextFormattingMode
    @State private var copiedFlag = false

    init(
        rawText: String,
        initialFormatted: String,
        initialMode: TextFormattingMode,
        normalizeCJKSpacing: Bool,
        primaryURL: URL?,
        language: AppLanguage,
        onTranslate: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.rawText = rawText
        self.normalizeCJKSpacing = normalizeCJKSpacing
        self.primaryURL = primaryURL
        self.language = language
        self.onTranslate = onTranslate
        self.onClose = onClose
        _text = State(initialValue: initialFormatted)
        _formattingMode = State(initialValue: initialMode)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Picker("", selection: $formattingMode) {
                    Text(L10n.tr("ocr.formatting.smart", language: language)).tag(TextFormattingMode.smartParagraph)
                    Text(L10n.tr("ocr.formatting.preserve", language: language)).tag(TextFormattingMode.preserveLines)
                    Text(L10n.tr("ocr.formatting.compact", language: language)).tag(TextFormattingMode.singleLine)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .onChange(of: formattingMode) { _, newValue in
                    text = TextFormatting.format(rawText, mode: newValue, normalizeCJKSpacing: normalizeCJKSpacing)
                }
            }

            TextEditor(text: $text)
                .font(.system(size: 13.5))
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))

            HStack {
                Text("\(text.count) chars")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let url = primaryURL {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        Label(L10n.tr("ocr.open_url", language: language), systemImage: "safari")
                    }
                    .controlSize(.small)
                }

                Spacer()

                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    copiedFlag = true
                } label: {
                    Label(
                        copiedFlag ? "✓" : L10n.tr("ocr.copy_all", language: language),
                        systemImage: "doc.on.doc"
                    )
                }
                .buttonStyle(.bordered)

                Button {
                    onTranslate(text)
                } label: {
                    Label(L10n.tr("ocr.send_translate", language: language), systemImage: "translate")
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(minWidth: 460, minHeight: 280)
    }
}
