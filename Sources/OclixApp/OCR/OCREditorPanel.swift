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
        promptOpenQRLinks: Bool,
        enableTranslate: Bool,
        language: AppLanguage,
        onTranslate: @escaping (String) -> Void
    ) {
        let retiring = panel
        retiring?.orderOut(nil)
        panel = nil
        if let retiring {
            DispatchQueue.main.async { _ = retiring }
        }

        let width: CGFloat = 560
        let height: CGFloat = 390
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
        p.isReleasedWhenClosed = false
        p.hidesOnDeactivate = false
        p.minSize = NSSize(width: 480, height: 320)
        p.setFrameAutosaveName("OclixOCREditorPanel")
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let detectedURLs: [URL] = promptOpenQRLinks ? output.allURLs : []
        let view = OCREditorView(
            rawText: output.rawText,
            initialFormatted: output.formattedText,
            initialMode: initialMode,
            normalizeCJKSpacing: normalizeCJKSpacing,
            detectedURLs: detectedURLs,
            enableTranslate: enableTranslate,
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

    public func close() {
        let retiring = panel
        retiring?.orderOut(nil)
        panel = nil
        if let retiring {
            DispatchQueue.main.async { _ = retiring }
        }
    }
}

private struct OCREditorView: View {
    let rawText: String
    let normalizeCJKSpacing: Bool
    let detectedURLs: [URL]
    let enableTranslate: Bool
    let language: AppLanguage
    let onTranslate: (String) -> Void
    let onClose: () -> Void

    @State private var text: String
    @State private var formattingMode: TextFormattingMode
    @State private var lastAutoFormattedText: String
    @State private var copiedFlag = false
    @State private var copyGeneration: Int = 0

    init(
        rawText: String,
        initialFormatted: String,
        initialMode: TextFormattingMode,
        normalizeCJKSpacing: Bool,
        detectedURLs: [URL],
        enableTranslate: Bool,
        language: AppLanguage,
        onTranslate: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.rawText = rawText
        self.normalizeCJKSpacing = normalizeCJKSpacing
        self.detectedURLs = detectedURLs
        self.enableTranslate = enableTranslate
        self.language = language
        self.onTranslate = onTranslate
        self.onClose = onClose
        _text = State(initialValue: initialFormatted)
        _lastAutoFormattedText = State(initialValue: initialFormatted)
        _formattingMode = State(initialValue: initialMode)
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(L10n.tr("ocr.formatting_mode", language: language))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                // Use menu picker so long Chinese/English formatting mode titles are never truncated!
                Picker(L10n.tr("ocr.formatting_mode", language: language), selection: $formattingMode) {
                    Text(L10n.tr("ocr.formatting.smart", language: language)).tag(TextFormattingMode.smartParagraph)
                    Text(L10n.tr("ocr.formatting.preserve", language: language)).tag(TextFormattingMode.preserveLines)
                    Text(L10n.tr("ocr.formatting.compact", language: language)).tag(TextFormattingMode.singleLine)
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel(L10n.tr("ocr.formatting_mode", language: language))
                .onChange(of: formattingMode) { _, newValue in
                    let source = (text == lastAutoFormattedText) ? rawText : text
                    let reformatted = TextFormatting.format(source, mode: newValue, normalizeCJKSpacing: normalizeCJKSpacing)
                    text = reformatted
                    if source == rawText {
                        lastAutoFormattedText = reformatted
                    }
                    copiedFlag = false
                }
            }

            TextEditor(text: $text)
                .font(.system(size: 13.5))
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.12)))
                .onChange(of: text) { _, _ in
                    if copiedFlag { copiedFlag = false }
                }

            if !detectedURLs.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(detectedURLs, id: \.absoluteString) { url in
                            HStack(spacing: 8) {
                                Image(systemName: "qrcode")
                                    .foregroundStyle(Color.accentColor)
                                Text(url.absoluteString)
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                                    .lineLimit(2)
                                    .help(url.absoluteString)
                                Spacer()
                                Button {
                                    NSWorkspace.shared.open(url)
                                } label: {
                                    Label(L10n.tr("ocr.open_url", language: language), systemImage: "safari")
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
                .frame(maxHeight: 84)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 7))
            }

            HStack {
                Text(L10n.tr("ocr.char_count", language: language, text.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button(L10n.tr("ocr.close", language: language), action: onClose)
                    .buttonStyle(.bordered)
                    .keyboardShortcut(.escape, modifiers: [])

                Button {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString(text, forType: .string)
                    copiedFlag = true
                    copyGeneration &+= 1
                    let gen = copyGeneration
                    Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        if copyGeneration == gen {
                            copiedFlag = false
                        }
                    }
                } label: {
                    Label(
                        L10n.tr(copiedFlag ? "common.copied" : "ocr.copy_all", language: language),
                        systemImage: copiedFlag ? "checkmark" : "doc.on.doc"
                    )
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L10n.tr(copiedFlag ? "common.copied" : "ocr.copy_all", language: language))

                if enableTranslate {
                    Button {
                        onTranslate(text)
                    } label: {
                        Label(L10n.tr("ocr.send_translate", language: language), systemImage: "translate")
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
        .frame(minWidth: 480, minHeight: 320)
    }
}
