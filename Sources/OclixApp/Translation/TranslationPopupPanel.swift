import AppKit
import Foundation
import OclixCore
import SwiftUI

@MainActor
public final class TranslationPopupController {
    private var activePanel: TranslationFloatingPanel?
    private var activeRequestID: UUID?
    private var activeHoverSessionID: UUID?
    private var pinnedPanels: [UUID: TranslationFloatingPanel] = [:]
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var localKeyMonitor: Any?

    public var onDoubleClickWord: ((String, CGPoint) -> Void)?
    public var onToggleVocabulary: ((TranslationResult) -> Bool)?
    public var isWordSaved: ((String) -> Bool)?
    public var onRetryAfterLanguagePackDownload: ((String, CGPoint, UUID) -> Void)?
    public var onActiveDismissed: ((UUID?) -> Void)?

    public init() {}

    public func containsScreenPoint(_ point: CGPoint) -> Bool {
        if let active = activePanel, active.frame.insetBy(dx: -16, dy: -16).contains(point) {
            return true
        }
        return pinnedPanels.values.contains { $0.frame.contains(point) }
    }

    public func showLoading(
        near anchorInAppKit: CGPoint,
        sourcePreview: String,
        language: AppLanguage,
        requestID: UUID,
        hoverSessionID: UUID? = nil
    ) {
        let placeholder = TranslationResult(
            sourceText: sourcePreview,
            translatedText: L10n.tr("trans.popup.translating", language: language),
            sourceLanguageCode: "…",
            targetLanguageCode: "…",
            engineUsed: "Oclix"
        )
        present(
            result: placeholder,
            near: anchorInAppKit,
            language: language,
            speechAccent: .american,
            requestID: requestID,
            hoverSessionID: hoverSessionID,
            isLoading: true
        )
    }

    public func present(
        result: TranslationResult,
        near anchorInAppKit: CGPoint,
        language: AppLanguage,
        speechAccent: SpeechAccent,
        requestID: UUID,
        hoverSessionID: UUID? = nil,
        isLoading: Bool = false
    ) {
        let screen = NSScreen.screens.first(where: { $0.frame.contains(anchorInAppKit) }) ?? NSScreen.main
        let visible = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let cardWidth: CGFloat = result.isSingleWord ? 370 : 450
        let cardHeight: CGFloat = estimateHeight(for: result)

        let clamped = ScreenCoordinateMapper.clampPopupOrigin(
            anchorInAppKit: Point2D(x: anchorInAppKit.x, y: anchorInAppKit.y),
            popupSize: (width: Double(cardWidth), height: Double(cardHeight)),
            visibleFrame: Rect2D(
                x: visible.origin.x,
                y: visible.origin.y,
                width: visible.width,
                height: visible.height
            )
        )

        let frame = NSRect(x: clamped.x, y: clamped.y, width: cardWidth, height: cardHeight)

        let panel: TranslationFloatingPanel
        if let existing = activePanel {
            panel = existing
            panel.setFrame(frame, display: true)
        } else {
            panel = TranslationFloatingPanel(
                contentRect: frame,
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            panel.level = .floating
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isMovableByWindowBackground = true
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            activePanel = panel
        }

        activeRequestID = requestID
        activeHoverSessionID = hoverSessionID

        let panelID = UUID()
        let savedInitial = result.isPersistableResult ? (isWordSaved?(result.sourceText) ?? false) : false

        let cardView = TranslationCardView(
            result: result,
            language: language,
            speechAccent: speechAccent,
            isLoading: isLoading,
            initialPinned: false,
            initialSaved: savedInitial,
            onPinToggle: { [weak self, weak panel] pinned in
                guard let self, let panel else { return }
                if panel === self.activePanel {
                    if pinned {
                        self.pinnedPanels[panelID] = panel
                        self.activePanel = nil
                        self.activeRequestID = nil
                        self.activeHoverSessionID = nil
                        self.syncDismissMonitors()
                    }
                } else if !pinned {
                    self.pinnedPanels.removeValue(forKey: panelID)
                    panel.orderOut(nil)
                }
            },
            onSaveVocab: { [weak self] in
                guard result.isPersistableResult else { return false }
                return self?.onToggleVocabulary?(result) ?? false
            },
            onDownloadLangPack: { [weak self] in
                let outcome = await AppleTranslationBridge.shared.prepareLanguagePack(
                    sourceCode: result.sourceLanguageCode,
                    targetCode: result.targetLanguageCode
                )
                await PermissionManager.shared.refreshAll()
                // Only retry if this exact popup & requestID are STILL active (never resurface after dismiss or engine switch!)
                if outcome == .ready, let self, self.activeRequestID == requestID {
                    self.onRetryAfterLanguagePackDownload?(result.sourceText, anchorInAppKit, requestID)
                }
                return outcome
            },
            onDoubleClickWord: { [weak self, weak panel] word in
                let anchor = panel?.frame.origin ?? anchorInAppKit
                self?.onDoubleClickWord?(word, CGPoint(x: anchor.x + 24, y: anchor.y + 40))
            },
            onClose: { [weak self, weak panel] in
                guard let self, let panel else { return }
                if panel === self.activePanel {
                    self.dismissUnpinned()
                } else {
                    self.pinnedPanels.removeValue(forKey: panelID)
                    panel.orderOut(nil)
                }
            }
        )

        panel.contentView = NSHostingView(rootView: cardView)
        panel.orderFrontRegardless()
        syncDismissMonitors()
    }

    public func dismissUnpinned() {
        let hadActive = activePanel != nil
        let dismissedID = activeRequestID
        activePanel?.orderOut(nil)
        activePanel = nil
        activeRequestID = nil
        activeHoverSessionID = nil
        syncDismissMonitors()
        if hadActive {
            onActiveDismissed?(dismissedID)
        }
    }

    /// Dismisses the active unpinned card ONLY if it belongs to the specified hover session ID
    /// (prevents a stale hover release from closing a manual capture or selection card).
    public func dismissIfOwnedByHoverSession(_ sessionID: UUID) {
        guard activeHoverSessionID == sessionID else { return }
        dismissUnpinned()
    }

    /// Dismisses the active unpinned card ONLY if it belongs to the specified request ID
    /// (prevents a stale/cancelled request from closing a newer request's card).
    public func dismissIfMatchingRequestID(_ requestID: UUID) {
        guard activeRequestID == requestID else { return }
        dismissUnpinned()
    }

    /// Centralized monitor lifecycle: installs monitors iff an active unpinned panel exists,
    /// removing them immediately on dismiss or pin (zero leaked monitors).
    private func syncDismissMonitors() {
        if activePanel == nil {
            if let m = globalClickMonitor { NSEvent.removeMonitor(m); globalClickMonitor = nil }
            if let m = localClickMonitor { NSEvent.removeMonitor(m); localClickMonitor = nil }
            if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
            return
        }

        if globalClickMonitor == nil {
            globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, let panel = self.activePanel else { return }
                    if !panel.frame.contains(NSEvent.mouseLocation) {
                        self.dismissUnpinned()
                    }
                }
            }
        }

        if localClickMonitor == nil {
            localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let panel = self.activePanel else { return event }
                if event.window !== panel && !panel.frame.contains(NSEvent.mouseLocation) {
                    self.dismissUnpinned()
                }
                return event
            }
        }

        if localKeyMonitor == nil {
            localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.activePanel != nil else { return event }
                if event.keyCode == 53 { // ESC dismisses active unpinned popup
                    self.dismissUnpinned()
                    return nil
                }
                return event
            }
        }
    }

    private func estimateHeight(for result: TranslationResult) -> CGFloat {
        var h: CGFloat = 178
        if result.dictionaryEntry != nil {
            let senseCount = result.dictionaryEntry?.senses.count ?? 0
            h += CGFloat(min(4, max(1, senseCount)) * 42 + 28)
        }
        if result.sourceText.count > 80 || result.translatedText.count > 80 {
            h += 90
        }
        if result.needsLanguagePackDownload || result.isError {
            h += 48
        }
        return min(540, max(188, h))
    }
}

private final class TranslationFloatingPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct TranslationCardView: View {
    let result: TranslationResult
    let language: AppLanguage
    let speechAccent: SpeechAccent
    let isLoading: Bool
    let onPinToggle: (Bool) -> Void
    let onSaveVocab: () -> Bool
    let onDownloadLangPack: () async -> LanguagePackPreparationOutcome
    let onDoubleClickWord: (String) -> Void
    let onClose: () -> Void

    @State private var isPinned: Bool
    @State private var isSaved: Bool
    @State private var copiedTarget = false
    @State private var isDownloadingPack = false
    @State private var downloadFeedback: String?

    init(
        result: TranslationResult,
        language: AppLanguage,
        speechAccent: SpeechAccent,
        isLoading: Bool,
        initialPinned: Bool,
        initialSaved: Bool,
        onPinToggle: @escaping (Bool) -> Void,
        onSaveVocab: @escaping () -> Bool,
        onDownloadLangPack: @escaping () async -> LanguagePackPreparationOutcome,
        onDoubleClickWord: @escaping (String) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.result = result
        self.language = language
        self.speechAccent = speechAccent
        self.isLoading = isLoading
        self.onPinToggle = onPinToggle
        self.onSaveVocab = onSaveVocab
        self.onDownloadLangPack = onDownloadLangPack
        self.onDoubleClickWord = onDoubleClickWord
        self.onClose = onClose
        _isPinned = State(initialValue: initialPinned)
        _isSaved = State(initialValue: initialSaved)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Header bar
            HStack(spacing: 8) {
                Image(systemName: "translate")
                    .foregroundStyle(.blue)
                    .font(.system(size: 13, weight: .semibold))

                Text("\(result.sourceLanguageCode) → \(result.targetLanguageCode)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)

                Text(result.engineUsed)
                    .font(.system(size: 10.5, weight: .medium))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .foregroundStyle(Color.accentColor)

                Spacer()

                Button {
                    SpeechService.shared.speak(
                        result.sourceText,
                        languageCode: result.sourceLanguageCode,
                        accent: speechAccent
                    )
                } label: {
                    Image(systemName: "speaker.wave.2")
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .help(L10n.tr("trans.popup.speak", language: language))

                Button {
                    isSaved = onSaveVocab()
                } label: {
                    Image(systemName: isSaved ? "star.fill" : "star")
                        .foregroundStyle(isSaved ? .yellow : .secondary)
                        .font(.system(size: 12.5))
                }
                .buttonStyle(.plain)
                .disabled(isLoading || !result.isPersistableResult)
                .help(L10n.tr(isSaved ? "trans.popup.saved_vocab" : "trans.popup.save_vocab", language: language))

                Button {
                    isPinned.toggle()
                    onPinToggle(isPinned)
                } label: {
                    Image(systemName: isPinned ? "pin.fill" : "pin")
                        .foregroundStyle(isPinned ? Color.accentColor : .secondary)
                        .font(.system(size: 12))
                }
                .buttonStyle(.plain)
                .disabled(isLoading)
                .help(L10n.tr("trans.popup.pin", language: language))

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(result.sourceText)
                                .font(.system(size: result.isSingleWord ? 16 : 13, weight: result.isSingleWord ? .bold : .medium))
                                .textSelection(.enabled)

                            if let phonetic = result.dictionaryEntry?.phonetic {
                                Text(phonetic)
                                    .font(.system(size: 12, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if !result.isSingleWord && !isLoading {
                            InteractiveWordStrip(text: result.sourceText, onDoubleClickWord: onDoubleClickWord)
                        }
                    }

                    // Translated result or structured error card
                    if result.isError, let errMsg = result.errorMessage {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(errMsg)
                                .font(.system(size: 13))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    } else {
                        HStack(alignment: .top, spacing: 8) {
                            if isLoading {
                                ProgressView().controlSize(.small)
                            }
                            Text(result.translatedText)
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    if result.needsLanguagePackDownload {
                        HStack(spacing: 8) {
                            Button {
                                isDownloadingPack = true
                                downloadFeedback = L10n.tr("trans.lang_pack_downloading", language: language)
                                Task {
                                    let outcome = await onDownloadLangPack()
                                    isDownloadingPack = false
                                    switch outcome {
                                    case .ready:
                                        downloadFeedback = L10n.tr("trans.lang_pack_ready", language: language)
                                    case .unsupported:
                                        downloadFeedback = L10n.tr("perm.status.unsupported", language: language)
                                    case .failed(let msg):
                                        downloadFeedback = L10n.tr("trans.lang_pack_failed", language: language, msg)
                                    }
                                }
                            } label: {
                                Label(L10n.tr("trans.popup.download_lang_pack", language: language), systemImage: "arrow.down.circle.fill")
                                    .font(.system(size: 12, weight: .semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(isDownloadingPack)

                            if isDownloadingPack {
                                ProgressView().controlSize(.small)
                            }
                        }

                        if let feedback = downloadFeedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    // Dictionary POS senses
                    if let dict = result.dictionaryEntry, !dict.senses.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(L10n.tr("trans.popup.dictionary", language: language))
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(.secondary)

                            ForEach(dict.senses) { sense in
                                HStack(alignment: .top, spacing: 6) {
                                    if !sense.partOfSpeech.isEmpty {
                                        Text(sense.partOfSpeech)
                                            .font(.system(size: 11, weight: .bold, design: .serif))
                                            .foregroundStyle(Color.accentColor)
                                            .frame(width: 34, alignment: .leading)
                                    }
                                    Text(sense.definitions.joined(separator: " · "))
                                        .font(.system(size: 12))
                                        .foregroundStyle(.secondary)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
            }

            // Footer actions
            HStack(spacing: 8) {
                if !result.isSingleWord && !isLoading {
                    Text(L10n.tr("trans.popup.double_click_hint", language: language))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button {
                    copyToClipboard(result.sourceText)
                } label: {
                    Text(L10n.tr("trans.popup.copy_source", language: language))
                        .font(.system(size: 11.5))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isLoading)

                Button {
                    copyToClipboard(result.translatedText)
                    copiedTarget = true
                } label: {
                    Text(copiedTarget ? "✓" : L10n.tr("trans.popup.copy_result", language: language))
                        .font(.system(size: 11.5, weight: .semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(isLoading || !result.isPersistableResult)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        )
    }

    private func copyToClipboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }
}

/// Clickable word tokens under a multi-word sentence so users can double-click any word for instant secondary lookup.
private struct InteractiveWordStrip: View {
    let text: String
    let onDoubleClickWord: (String) -> Void

    private var words: [String] {
        var seen = Set<String>()
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: .byWords) { sub, _, _, _ in
            guard let w = sub?.trimmingCharacters(in: .whitespacesAndNewlines), !w.isEmpty else { return }
            let isCJKWord = w.contains(where: { TextFormatting.isCJK($0) })
            let isAlphaWord = w.count >= 2 && w.allSatisfy({ $0.isLetter || $0 == "-" })
            guard isCJKWord || isAlphaWord else { return }
            let key = w.lowercased()
            if seen.insert(key).inserted {
                result.append(w)
            }
        }
        return Array(result.prefix(24))
    }

    var body: some View {
        if !words.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(words, id: \.self) { word in
                        Text(word)
                            .font(.system(size: 11))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 5))
                            .onTapGesture(count: 2) {
                                onDoubleClickWord(word)
                            }
                    }
                }
            }
        }
    }
}
